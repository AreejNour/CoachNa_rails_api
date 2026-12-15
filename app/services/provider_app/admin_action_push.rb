module ProviderApp
  # Tells a provider that a CoachNa admin cancelled / moved / re-coached one
  # of its sessions: to the provider owner and to the session's coach (the owner when coach_id is NULL).
  # One push per gym user; removed users and ids in `already_pushed` are skipped.
  module AdminActionPush
    TEXT = {
      cancelled: { type: "session_cancelled",
                   title: { ar: "ألغى فريق كوتشنا حصتك", en: "CoachNa admin cancelled your session" } },
      rescheduled: { type: "session_rescheduled",
                     title: { ar: "غيّر فريق كوتشنا موعد حصتك", en: "CoachNa admin moved your session" } },
      coach_changed: { type: "session_coach_changed_by_admin",
                       title: { ar: "غيّر فريق كوتشنا مدرب حصتك", en: "CoachNa admin changed your session's coach" } }
    }.freeze

    def self.call(provider:, slot:, action:, already_pushed: [])
      text = TEXT.fetch(action)
      owner = provider.gym_users.find_by(is_owner: true)
      recipients = [ owner, SessionCoachPush.coach_of(slot, provider) ].compact.uniq(&:id)
      recipients.each do |gym_user|
        next if gym_user.status == "removed" || already_pushed.include?(gym_user.id)

        CoachApp::Outbox.push!(
          payload: { recipient: { type: "provider", id: gym_user.id }, title: text[:title],
                     body: { ar: SessionCoachPush.line(slot, :ar), en: SessionCoachPush.line(slot, :en) },
                     data: { screen: "provider_sessions", slotId: slot.id, coachId: SessionCoachPush.coach_of(slot, provider)&.id }.compact },
          type: text[:type]
        )
      end
    end
  end
end
