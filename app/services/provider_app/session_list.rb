module ProviderApp
  # What the sessions list (SessionListContext) shares with code that isn't in layers yet: session history, one session's
  # page, and the changes to a session, which answer with the session as it is after.
  module SessionList
    # `coach_id`: the owner's id also matches the owner's own (coach_id NULL) slots.
    def self.filter_by_coach(slots, coach_id, owner)
      owner && coach_id == owner.id ? slots.where(coach_id: [ nil, owner.id ]) : slots.where(coach_id: coach_id)
    end

    def self.json(slot, owner) = SessionRowDto.call(slot, owner)
  end
end
