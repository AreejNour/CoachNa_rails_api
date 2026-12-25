require "test_helper"

class ProviderApp::DocumentsControllerTest < ActionDispatch::IntegrationTest
  FIXTURE_PATH = Rails.root.join("test", "fixtures", "files", "doc.jpg").to_s

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887755",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
    @stored_paths = []
  end

  teardown do
    @stored_paths.each { |p| File.delete(p) if File.exist?(p) }
    provider_dir = Rails.root.join("storage", "documents", @provider.id.to_s).to_s
    Dir.rmdir(provider_dir) if Dir.exist?(provider_dir) && Dir.empty?(provider_dir)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body.slice("success", "error"))
  end

  def uploaded_file
    Rack::Test::UploadedFile.new(FIXTURE_PATH, "image/jpeg")
  end

  def post_document(kind:, file: nil, extra_params: {}, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    file  ||= uploaded_file
    post "/provider/documents",
      params:  { kind: kind, file: file }.merge(extra_params),
      headers: headers
  end

  def track_doc(doc)
    @stored_paths << doc.file_path if doc.respond_to?(:file_path)
    doc
  end

  def track_created
    doc = Document.order(:created_at).last
    @stored_paths << doc.file_path
    doc
  end

  # --- POST create ---

  test "POST id_front returns 201 with kind id_front and status pending" do
    post_document(kind: "id_front")
    track_created

    assert_response :created
    doc = data["document"]
    assert_equal "id_front", doc["kind"]
    assert_equal "pending",  doc["status"]
    assert doc["id"].present?
    assert_nil doc["name"]
    assert_nil doc["issuer"]
    refute doc.key?("file_path"), "file_path must not be exposed"
  end

  test "POST id_front twice replaces the first (singleton)" do
    post_document(kind: "id_front")
    track_created
    assert_response :created
    first_id = data["document"]["id"]

    post_document(kind: "id_front")
    track_created
    assert_response :created
    second_id = data["document"]["id"]

    assert_not_equal first_id, second_id

    get "/provider/documents", headers: auth_headers
    assert_response :ok
    ids = data["documents"].select { |d| d["kind"] == "id_front" }.map { _1["id"] }
    assert_equal 1, ids.size, "only one id_front should remain"
    assert_includes ids, second_id
  end

  test "POST certification with name and issuer returns 201" do
    post_document(kind: "certification", extra_params: { name: "CPT", issuer: "NASM" })
    track_created

    assert_response :created
    doc = data["document"]
    assert_equal "certification", doc["kind"]
    assert_equal "CPT",           doc["name"]
    assert_equal "NASM",          doc["issuer"]
  end

  test "POST certification without name returns 400" do
    post_document(kind: "certification", extra_params: { issuer: "NASM" })

    assert_failure :bad_request, "validation failed"
  end

  test "POST certification without issuer returns 400" do
    post_document(kind: "certification", extra_params: { name: "CPT" })

    assert_failure :bad_request, "validation failed"
  end

  test "POST with unsupported content type returns 400" do
    text_file = Rack::Test::UploadedFile.new(
      Rails.root.join("test", "fixtures", "files", "doc.jpg").to_s, "text/plain"
    )
    post_document(kind: "id_front", file: text_file)

    assert_failure :bad_request, "validation failed"
  end

  test "POST without token returns 401" do
    post_document(kind: "id_front", token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  test "POST id_front with name present returns 400 (id docs must not have name)" do
    post_document(kind: "id_front", extra_params: { name: "some name" })

    assert_failure :bad_request, "validation failed"
  end

  test "POST commercial_registration twice keeps one (singleton)" do
    post_document(kind: "commercial_registration")
    track_created
    assert_response :created
    post_document(kind: "commercial_registration")
    track_created
    assert_response :created

    assert_equal 1, @provider.documents.where(kind: "commercial_registration").count
  end

  test "POST commercial_registration with a name returns 400" do
    post_document(kind: "commercial_registration", extra_params: { name: "CR" })

    assert_failure :bad_request, "validation failed"
  end

  # --- GET index ---

  test "GET index lists all documents for the current provider" do
    doc1 = Document.create!(provider: @provider, kind: "id_front",  file_path: "fake1", status: "pending")
    doc2 = Document.create!(provider: @provider, kind: "id_back",   file_path: "fake2", status: "pending")

    get "/provider/documents", headers: auth_headers

    assert_response :ok
    ids = data["documents"].map { _1["id"] }
    assert_includes ids, doc1.id
    assert_includes ids, doc2.id
  end

  test "GET index does not list another provider's documents" do
    other_provider = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other Branch", status: "active")
    other_doc = Document.create!(provider: other_provider, kind: "id_front", file_path: "fake_other", status: "pending")

    get "/provider/documents", headers: auth_headers

    assert_response :ok
    ids = data["documents"].map { _1["id"] }
    assert_not_includes ids, other_doc.id
  end

  test "GET index without token returns 401" do
    get "/provider/documents"

    assert_failure :unauthorized, "unauthorized"
  end

  # --- DELETE destroy ---

  test "DELETE a pending document removes it" do
    post_document(kind: "id_front")
    doc = track_created
    assert_response :created

    delete "/provider/documents/#{doc.id}", headers: auth_headers

    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)
    assert_nil Document.find_by(id: doc.id)
  end

  test "DELETE an approved document returns 409" do
    doc = Document.create!(provider: @provider, kind: "id_front", file_path: "fake_approved", status: "approved")

    delete "/provider/documents/#{doc.id}", headers: auth_headers

    assert_failure :conflict, "cannot delete an approved document"
    assert Document.exists?(doc.id)
  end

  test "DELETE another provider's document returns 404" do
    other_provider = Provider.create!(name: "Other2", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other2 Branch", status: "active")
    other_doc = Document.create!(provider: other_provider, kind: "id_back", file_path: "fake_other2", status: "pending")

    delete "/provider/documents/#{other_doc.id}", headers: auth_headers

    assert_failure :not_found, "not found"
  end

  test "DELETE without token returns 401" do
    doc = Document.create!(provider: @provider, kind: "id_front", file_path: "fake_unauthed", status: "pending")

    delete "/provider/documents/#{doc.id}"

    assert_failure :unauthorized, "unauthorized"
  end

  # --- GET file ---

  test "GET file returns 200 with the bytes and no-store Cache-Control" do
    post_document(kind: "id_front")
    doc = track_created
    assert_response :created

    get "/provider/documents/#{doc.id}/file", headers: auth_headers

    assert_response :ok
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "image/jpeg", response.media_type
  end

  test "GET file for another provider's document returns 404" do
    other_provider = Provider.create!(name: "Other3", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other3 Branch", status: "active")
    other_doc = Document.create!(provider: other_provider, kind: "id_front", file_path: "nonexistent", status: "pending")

    get "/provider/documents/#{other_doc.id}/file", headers: auth_headers

    assert_failure :not_found, "not found"
  end

  # --- a short-lived link to the file (to open a PDF on the phone) ---

  test "POST file-link gives a link that opens the file without signing in" do
    post_document(kind: "id_front")
    doc = track_created

    post "/provider/documents/#{doc.id}/file-link", headers: auth_headers

    assert_response :ok
    url = data["url"]
    assert_match %r{/provider/document-files\?t=}, url
    refute_includes url, @token
    get URI(url).request_uri
    assert_response :ok
    assert_equal "image/jpeg", response.media_type
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "POST file-link for another provider's document returns 404" do
    other_provider = Provider.create!(name: "Other4", kind: "trainer", status: "incomplete")
    other_doc = Document.create!(provider: other_provider, kind: "id_front", file_path: "nonexistent", status: "pending")

    post "/provider/documents/#{other_doc.id}/file-link", headers: auth_headers

    assert_failure :not_found, "not found"
  end

  test "POST file-link needs the sign-in" do
    post_document(kind: "id_front")
    doc = track_created

    post "/provider/documents/#{doc.id}/file-link"

    assert_response :unauthorized
  end

  test "a file link stops working after 5 minutes" do
    post_document(kind: "id_front")
    doc = track_created
    post "/provider/documents/#{doc.id}/file-link", headers: auth_headers
    path = URI(data["url"]).request_uri

    travel 6.minutes do
      get path
      assert_response :not_found
    end
  end

  test "a broken or made-up file link returns 404" do
    get "/provider/document-files?t=nonsense"
    assert_response :not_found
    get "/provider/document-files"
    assert_response :not_found
  end

  # --- locked after submit ---

  test "an incomplete provider may upload and replace an id" do
    post_document(kind: "id_front")
    track_created
    assert_response :created
    post_document(kind: "id_front")
    track_created
    assert_response :created
    assert_equal 1, @provider.documents.where(kind: "id_front").count
  end

  %w[pending_review approved].each do |status|
    test "#{status} provider gets 409 on create and destroy and the file is untouched" do
      doc = Document.create!(provider: @provider, kind: "id_front", file_path: "fake_kept", status: "approved")
      @provider.update!(status: status)

      post_document(kind: "id_front")
      assert_failure :conflict, "documents not editable"

      delete "/provider/documents/#{doc.id}", headers: auth_headers
      assert_failure :conflict, "documents not editable"

      assert Document.exists?(doc.id)
      assert_equal "fake_kept", doc.reload.file_path
    end
  end

  # --- a rejected document can be replaced in any live status ---

  def rejected(kind, name: nil, path: "fake_rejected")
    Document.create!(provider: @provider, kind: kind, name: name, issuer: name, file_path: path, status: "rejected", rejection_reason: "Blurry")
  end

  %w[incomplete pending_review approved].each do |status|
    test "#{status}: a rejected id is replaced by a pending one, the others stay locked" do
      old = rejected("id_front")
      back = Document.create!(provider: @provider, kind: "id_back", file_path: "fake_back", status: "approved")
      @provider.update!(status: status)
      post_document(kind: "id_front")
      assert_response :created
      assert_equal "pending", track_created.status
      assert_not Document.exists?(old.id)
      assert_equal status, @provider.reload.status
      next if status == "incomplete"

      [ "id_front", "id_back" ].each do |kind| # the new one is pending now, the other one approved
        post_document(kind: kind)
        assert_failure :conflict, "documents not editable"
      end
      assert Document.exists?(back.id)
    end
  end

  test "approved: replacesDocumentId says which certification; without it the only rejected one goes" do
    cpr, coach = rejected("certification", name: "CPR"), rejected("certification", name: "Coaching")
    @provider.update!(status: "approved")
    named = { name: "New", issuer: "ISSA" }
    post_document(kind: "certification", extra_params: named)
    assert_failure :unprocessable_entity, "invalid_replacement"
    post_document(kind: "id_front", extra_params: { replacesDocumentId: cpr.id })
    assert_failure :unprocessable_entity, "invalid_replacement"
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = Document.create!(provider: other, kind: "certification", name: "CPR", issuer: "x", file_path: "fake_theirs", status: "rejected")
    post_document(kind: "certification", extra_params: named.merge(replacesDocumentId: theirs.id))
    assert_failure :unprocessable_entity, "invalid_replacement"
    assert Document.exists?(theirs.id)

    post_document(kind: "certification", extra_params: named.merge(replacesDocumentId: cpr.id))
    assert_response :created
    track_created
    assert_equal [ false, true ], [ cpr, coach ].map { Document.exists?(_1.id) }
    post_document(kind: "certification", extra_params: named)
    assert_response :created
    track_created
    assert_not Document.exists?(coach.id)
    post_document(kind: "certification", extra_params: named)
    assert_failure :conflict, "documents not editable"
  end

  test "replacing a document that was not rejected, or at a suspended provider, is refused" do
    fine = Document.create!(provider: @provider, kind: "certification", name: "CPR", issuer: "x", file_path: "fake_fine", status: "approved")
    @provider.update!(status: "approved")
    post_document(kind: "certification", extra_params: { name: "N", issuer: "I", replacesDocumentId: fine.id })
    assert_failure :unprocessable_entity, "invalid_replacement"
    rejected("id_front")
    @provider.update!(status: "suspended")
    post_document(kind: "id_front")
    assert_failure :conflict, "documents not editable"
  end
end
