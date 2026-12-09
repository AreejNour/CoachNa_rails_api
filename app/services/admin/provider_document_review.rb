module Admin
  # The team's per-document review of a provider's verification documents (ID + certifications):
  # approving one, or rejecting it with a reason the coach sees in the app (they can upload a
  # replacement). The provider's status is untouched. Mirrors Admin::DocumentReview for coaches.
  module ProviderDocumentReview
    class Error < StandardError; end

    def self.approve!(document:)
      document.update!(status: "approved", rejection_reason: nil)
      document
    end

    def self.reject!(document:, reason:)
      stripped = reason.to_s.strip
      raise Error, "Write a reason telling the coach what to fix." if stripped.empty?

      document.update!(status: "rejected", rejection_reason: stripped)
      document
    end
  end
end
