module Admin
  # The team's per-document review: asking a coach to replace one document, with a note saying why.
  # The coach's status is untouched; they get an always-sent push and can upload a replacement
  # (CoachApp::Documents), which goes back to "in review".
  module DocumentReview
    class Error < StandardError; end

    def self.needs_replacement!(document:, note:)
      stripped = note.to_s.strip
      raise Error, "Write a note telling the coach what to fix." if stripped.empty?

      CoachDocument.transaction do
        document.update!(review_status: CoachDocument::NEEDS_REPLACEMENT, review_note: stripped,
                         reviewed_at: Time.current)
        CoachApp::CoachEvents.document_needs_replacement_push!(document.coach)
      end
      document
    end
  end
end
