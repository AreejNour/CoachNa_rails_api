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
        documents: @documents.entries.map { entry(_1) },
        academySets: academy_sets
      }
    end

    private

    # A3: per sport of the coach with per-coach documents, the academy's one set: `uploaded` (someone who may hold it has a file of
    # every document that isn't only rejected; `holderId`, the owner first), `approved` (the saved mark: what clients get).
    def academy_sets
      @documents.entries.map { _1.document }.uniq(&:sport_id).map do |document|
        set = @documents.sets.fetch(document.sport_id, {})
        { sport: document.sport_key, uploaded: !set[:holder_id].nil?, approved: set[:approved] == true, holderId: set[:holder_id] }
      end
    end

    def entry(entry)
      file = entry.shown
      { documentId: entry.document.id, sport: entry.document.sport_key, name: entry.document.name, showToClients: entry.document.show_to_clients,
        fileId: file&.id, status: entry.status, reason: file&.rejection_reason, isPdf: file&.pdf? || false, hasApproved: !entry.approved.nil? }
    end
  end
end
