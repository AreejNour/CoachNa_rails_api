module ProviderApp
  # Push (only, no in-app row) to the gym user who coaches a session. A NULL coach_id is the owner.
  # Never sent to the acting gym user (an admin actor is nobody to skip).
  module SessionCoachPush
    def self.coach_of(slot, provider)
      slot.coach_id ? provider.gym_users.find_by(id: slot.coach_id) : provider.gym_users.find_by(is_owner: true)
    end

    def self.line(slot, language)
      group = slot.kind == "group"
      kind = language == :ar ? (group ? "جماعية" : "خاصة") : (group ? "Group" : "Private")
      "#{kind} · #{ProviderApp::SessionTimeText.format(slot.starts_at, language)} · #{slot.branch.name}"
    end

    # `suffix` is { ar:, en: } appended to the body, or nil.
    def self.call!(gym_user, slot, actor:, title:, type:, suffix: nil)
      return if gym_user.nil? || gym_user.status == "removed" || (actor.is_a?(GymUser) && gym_user.id == actor.id)

      body = { ar: line(slot, :ar), en: line(slot, :en) }
      body = { ar: "#{body[:ar]} · #{suffix[:ar]}", en: "#{body[:en]} · #{suffix[:en]}" } if suffix
      CoachApp::Outbox.push!(
        payload: { recipient: { type: "provider", id: gym_user.id }, title: title, body: body,
                   data: { screen: "provider_sessions", slotId: slot.id } },
        type: type
      )
    end

    def self.for_slot!(slot, provider, actor:, title:, type:)
      call!(coach_of(slot, provider), slot, actor: actor, title: title, type: type)
    end
  end
end
