require "test_helper"
require "support/sport_documents"

# A3 Task 7: sending a rejected coach again needs no documents; the owner uploads for any sport the academy offers; a coach only
# for sports they teach.
class ProviderApp::SportDocumentServiceTest < ActionDispatch::IntegrationTest
  include SportDocuments

  setup do
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :tennis)
    @owner = @academy.gym_users.create!(name: "Nour", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", is_owner: true, coaches: false, approval_status: "waiting")
    @coach = @academy.gym_users.create!(name: "Sara", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", coaches: true, approval_status: "waiting")
    give_sports(@coach, :tennis)
    @auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  end

  def upload_for(member) = post("/provider/coaches/#{member.id}/sport-documents/#{swimming.id}/file", params: { file: photo }, headers: @auth)

  test "send again without documents" do
    @coach.update_columns(approval_status: "rejected", approval_reason: "No")
    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :success
    assert_equal "waiting", @coach.reload.approval_status
  end

  test "a coaching owner who doesn't teach swimming uploads a swimming document (any sport the academy offers)" do
    @owner.update_columns(coaches: true)
    upload_for(@owner)
    assert_response :created
  end

  test "a coach uploading a sport they don't teach is a 404" do
    upload_for(@coach)
    assert_response :not_found
  end

  # Owner's decision 2026-12-23: the owner sends sport coaching documents only while coaching; the academy's own documents
  # (ID, commercial registration) stay open to every owner.
  test "an owner who doesn't coach can't upload a sport document" do
    upload_for(@owner)
    assert_response :conflict
    assert_equal "To hide your coaches, you need to coach too. Turn on coaching for yourself and add your documents first.", response.parsed_body["error"]
  end

  test "an owner who doesn't coach still uploads the academy's documents" do
    @academy.update_columns(status: "incomplete") # the academy's own documents are editable while it is set up
    post "/provider/documents", params: { kind: "commercial_registration", file: Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/doc.jpg"), "image/jpeg") }, headers: @auth
    assert_response :created
    assert_equal [ "commercial_registration" ], @academy.documents.pluck(:kind)
  end
end
