module Admin
  # The academy coaches waiting for the team, oldest first: those not decided yet, and approved ones with a new card (a
  # sport added later, or a renewal). Only academies that were sent in or approved: while one is
  # still being set up there is nothing to check.
  module CoachApprovalQueue
    def self.waiting
      GymUser.coaching.joins(:provider).where(providers: { kind: "academy", status: %w[pending_review approved] })
             .where("gym_users.approval_status = 'waiting' OR (gym_users.approval_status = 'approved' AND gym_users.id IN (?))",
                    CoachCard.where(status: "waiting").select(:gym_user_id))
             .includes(:provider, :coach_cards).order(:approval_waiting_since, :id)
    end

    # [ready to check, cards missing]. An approved coach is here for a card that can be checked now, even if another is
    # still missing; a card of a sport they no longer teach isn't asked for any more.
    def self.split
      ready, missing = [], []
      waiting.each do |coach|
        if coach.approval_status == "waiting" then (ProviderApp::CoachApproval.complete?(coach) ? ready : missing) << coach
        elsif ProviderApp::CoachApproval.cards(coach).any? { _1[:open]&.status == "waiting" } then ready << coach
        end
      end
      [ ready, missing ]
    end

    def self.count = split.first.size
  end
end
