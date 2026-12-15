require "test_helper"

class Admin::ProviderDocumentReviewTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Coach Sara", kind: "trainer", status: "pending_review")
  end

  def doc(status: "pending", reason: nil)
    Document.create!(provider: @provider, kind: "certification", name: "CPR", file_path: "/nowhere",
                     status: status, rejection_reason: reason)
  end

  test "approve! marks the document approved and clears the reason" do
    document = doc(status: "rejected", reason: "blurry")

    Admin::ProviderDocumentReview.approve!(document: document)

    document.reload
    assert_equal "approved", document.status
    assert_nil document.rejection_reason
  end

  test "reject! stores the stripped reason" do
    document = doc

    Admin::ProviderDocumentReview.reject!(document: document, reason: "  blurry  ")

    document.reload
    assert_equal "rejected", document.status
    assert_equal "blurry", document.rejection_reason
  end

  test "reject! with a blank reason raises Error and leaves the document unchanged" do
    document = doc

    error = assert_raises(Admin::ProviderDocumentReview::Error) do
      Admin::ProviderDocumentReview.reject!(document: document, reason: "   ")
    end

    assert_equal "Write a reason telling the coach what to fix.", error.message
    assert_equal "pending", document.reload.status
  end

  test "reject! tells the owner, with a push that opens their documents" do
    owner = GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370099", is_owner: true, status: "active")
    Admin::ProviderDocumentReview.reject!(document: doc, reason: "Blurry")
    push = OutboxMessage.where(kind: "push").sole.payload
    assert_equal({ "type" => "provider", "id" => owner.id }, push["recipient"])
    assert_equal "provider_documents", push["data"]["screen"]
    assert_equal "A document needs replacing", push["title"]["en"]
    assert push["title"]["ar"].present?
  end
end
