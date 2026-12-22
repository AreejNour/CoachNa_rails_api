# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
require_relative "provider_events"

module Admin
  module OldNotify
    # The team's per-document review of a provider's verification documents (ID + certifications):
    # approving one, or rejecting it with a reason the coach sees in the app (they can upload a
    # replacement, and the owner is told). The provider's status is untouched. Mirrors Admin::DocumentReview for coaches.
    module ProviderDocumentReview
      class Error < StandardError; end

      def self.approve!(document:)
        document.update!(status: "approved", rejection_reason: nil)
        document
      end

      def self.reject!(document:, reason:)
        stripped = Admin::ReasonText.clean(reason)
        raise Error, "Write a reason telling the coach what to fix." if stripped.empty?
        raise Error, "The reason must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(stripped)

        Document.transaction do
          document.update!(status: "rejected", rejection_reason: stripped)
          ProviderApp::OldNotify::ProviderEvents.document_needs_replacement_push!(document.provider)
        end
        document
      end
    end
  end
end
