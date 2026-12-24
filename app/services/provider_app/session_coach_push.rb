module ProviderApp
  # Who coaches a session: its coach, or the owner when coach_id is NULL; at an academy nobody yet (A4: the academy will choose). (Its push went in Task 15a: the session notices go
  # through Notify, the words in Node's src/notify/catalog.)
  module SessionCoachPush
    def self.coach_of(slot, provider)
      return provider.gym_users.find_by(id: slot.coach_id) if slot.coach_id

      provider.gym_users.find_by(is_owner: true) unless provider.kind == "academy"
    end
  end
end
