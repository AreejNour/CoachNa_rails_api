module Admin
  # The academy coaches waiting for the team, oldest first: those not decided yet, and approved ones with a new file (a
  # sport added later, a new document, or a renewal). Only academies that were sent in or approved: while one is
  # still being set up there is nothing to check.
  module CoachApprovalQueue
    # `ready`: can be checked now. `missing`: documents aren't there yet. `documents`: of them all (CoachDocumentsDto).
    Split = Data.define(:ready, :missing, :documents)

    def self.waiting
      GymUser.coaching.joins(:provider).where(providers: { kind: "academy", status: %w[pending_review approved] })
             .where("gym_users.approval_status = 'waiting' OR (gym_users.approval_status = 'approved' AND gym_users.id IN (?))",
                    SportDocumentFile.where(status: "waiting").where.not(gym_user_id: nil).select(:gym_user_id))
             .includes(:provider, coach_sports: :sport).order(:approval_waiting_since, :id)
    end

    # An approved coach is ready for a file that can be checked now, even if another is still missing; a document of a sport they
    # no longer teach, or one that was removed, isn't asked for any more.
    def self.split
      coaches = waiting.to_a
      documents = ProviderApp::CoachDocumentsDto.load(coaches)
      new_ones, approved = coaches.partition { _1.approval_status == "waiting" }
      ready, missing = new_ones.partition { documents.for(_1).complete? }
      ready += approved.select { documents.for(_1).to_check? }
      Split.new(ready: ready.sort_by { [ _1.approval_waiting_since, _1.id ] }, missing: missing, documents: documents)
    end

    def self.count = split.ready.size
  end
end
