require "test_helper"

class Admin::ProviderDocumentUploadTest < ActiveSupport::TestCase
  PNG = "\x89PNG\r\n\x1A\n".b

  setup do
    @admin = AdminUser.create!(name: "Admin", email: "admin_#{SecureRandom.hex(4)}@example.com", password: "password123")
    @provider = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "trainer", name: "Captain Omar", phone: "1001234567", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
    @files_before = stored_files
  end

  teardown { (stored_files - @files_before).each { |path| File.delete(path) } }

  def stored_files = Dir.glob(File.join(ProviderApp::DocumentStorage.root, "**", "*")).select { |path| File.file?(path) }

  def upload(name = "id.png", type = "image/png")
    Rack::Test::UploadedFile.new(StringIO.new(PNG), type, true, original_filename: name)
  end

  def add(params) = Admin::ProviderDocumentUpload.call(provider: @provider, params: params)

  test "adds an approved document" do
    doc = add(kind: "id_front", file: upload)
    assert_equal [ "id_front", "approved" ], [ doc.kind, doc.status ]
    assert File.exist?(doc.file_path)
  end

  test "a new ID replaces the old one and its file" do
    old = add(kind: "id_front", file: upload)
    new = add(kind: "id_front", file: upload("new.png"))

    assert_equal [ new.id ], @provider.documents.where(kind: "id_front").pluck(:id)
    assert_not File.exist?(old.file_path)
  end

  test "a certification needs a name and issuer, and certifications add up" do
    error = assert_raises(Admin::ProviderDocumentUpload::Invalid) { add(kind: "certification", file: upload) }
    assert_equal "Certification needs a name and issuer.", error.message

    add(kind: "certification", file: upload, certification_name: "CPR", certification_issuer: "Red Crescent")
    add(kind: "certification", file: upload, certification_name: "Padel L1", certification_issuer: "FIP")
    assert_equal 2, @provider.documents.where(kind: "certification").count
  end

  test "refuses a kind the provider can't carry, a missing file and a bad type" do
    assert_raises(Admin::ProviderDocumentUpload::Invalid) { add(kind: "commercial_registration", file: upload) }
    assert_raises(Admin::ProviderDocumentUpload::Invalid) { add(kind: "id_back") }
    error = assert_raises(Admin::ProviderDocumentUpload::Invalid) { add(kind: "id_back", file: upload("a.gif", "image/gif")) }
    assert_equal "The file must be a JPG, PNG or PDF up to 10 MB.", error.message
    assert_equal 0, @provider.documents.count
    assert_equal @files_before.sort, stored_files.sort
  end

  test "refuses a deactivated provider" do
    @provider.update!(status: "deactivated")
    assert_raises(Admin::ProviderEditing::Error) { add(kind: "id_front", file: upload) }
  end
end
