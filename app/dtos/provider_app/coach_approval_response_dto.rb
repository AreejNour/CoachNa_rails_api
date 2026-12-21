module ProviderApp
  # Where a coach stands with CoachNa, for the owner's app.
  class CoachApprovalResponseDto
    # `documents`: the coach's, from CoachDocumentsDto#for.
    def initialize(coach, documents) = (@coach, @documents = coach, documents)

    def as_json(*)
      {
        status: @coach.approval_status,
        reason: (@coach.approval_reason if @coach.approval_status == "rejected"),
        complete: @documents.complete?,
        documents: @documents.entries.map { entry(_1) }
      }
    end

    private

    def entry(entry)
      file = entry.shown
      { documentId: entry.document.id, sport: entry.document.sport_key, name: entry.document.name, showToClients: entry.document.show_to_clients,
        fileId: file&.id, status: entry.status, reason: file&.rejection_reason, isPdf: file&.pdf? || false, hasApproved: !entry.approved.nil? }
    end
  end
end
