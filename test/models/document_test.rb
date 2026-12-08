require "test_helper"

class DocumentTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
  end

  test "valid with kind id_front" do
    doc = Document.new(
      provider: @provider,
      kind: "id_front",
      file_path: "/uploads/id_front.jpg"
    )
    assert doc.valid?
  end

  test "invalid with kind bogus" do
    doc = Document.new(
      provider: @provider,
      kind: "bogus",
      file_path: "/uploads/bogus.jpg"
    )
    assert_not doc.valid?
    assert_includes doc.errors[:kind], "is not included in the list"
  end
end
