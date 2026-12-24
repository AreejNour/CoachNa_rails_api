module ProviderApp
  # What the sessions list (SessionListContext) shares with code that isn't in layers yet: session history, one session's
  # page, and the changes to a session, which answer with the session as it is after.
  module SessionList
    # `coach_id`: the owner's id also matches the owner's own (coach_id NULL) slots. `owner`: from `stand_in`, nil at an academy.
    def self.filter_by_coach(slots, coach_id, owner)
      owner && coach_id == owner.id ? slots.where(coach_id: [ nil, owner.id ]) : slots.where(coach_id: coach_id)
    end

    def self.json(slot, owner) = SessionRowDto.call(slot, owner)

    # Who a session with no coach is: the owner (a private coach is their own owner), but nobody at an academy, where no coach
    # means the academy will choose (A4); the owner's own sessions there carry the owner's id.
    def self.stand_in(provider) = (provider.gym_users.find_by(is_owner: true) unless provider.kind == "academy")
  end
end
