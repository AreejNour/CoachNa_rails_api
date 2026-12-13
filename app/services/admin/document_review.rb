module Admin
  # The team's per-document review: approving one document, or asking a coach to replace one with a
  # note saying why.
  # The coach's status is untouched; they get an always-sent push and can upload a replacement
  # (CoachApp::Documents), which goes back to "in review".
  module DocumentReview
    class Error < StandardError; end

    # For a document added or replaced after the coach was approved. No push.
    def self.approve!(document:)
      document.update!(review_status: CoachDocument::APPROVED, review_note: nil, reviewed_at: Time.current)
      document
    end

    def self.needs_replacement!(document:, note:)
      stripped = Admin::ReasonText.clean(note)
      raise Error, "Write a note telling the coach what to fix." if stripped.empty?
      raise Error, "The note must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(stripped)

      CoachDocument.transaction do
        document.update!(review_status: CoachDocument::NEEDS_REPLACEMENT, review_note: stripped,
                         reviewed_at: Time.current)
        CoachApp::CoachEvents.document_needs_replacement_push!(document.coach)
      end
      document
    end
  end
end
