module Admin
  # Tells a coach that an admin changed their packages or intake questions. At most one push per
  # coach per kind per THROTTLE, so a run of edits sends a single notification.
  # Title/body are { "ar", "en" } hashes: the push worker reads title[language] / body[language]
  # (same shape as CoachApp::CoachEvents::PUSH).
  module CoachContentNotice
    THROTTLE = 10.minutes
    TITLE = { "ar" => "CoachNa", "en" => "CoachNa" }.freeze
    BODIES = {
      packages: { "ar" => "حدّث فريق CoachNa باقاتك", "en" => "CoachNa updated your packages" },
      intake: { "ar" => "حدّث فريق CoachNa أسئلة التقييم الخاصة بك", "en" => "CoachNa updated your intake questions" }
    }.freeze

    # Returns true when a push was queued, false when throttled.
    def self.notify!(coach, kind)
      body = BODIES.fetch(kind)
      return false if recently_sent?(coach, kind)

      CoachApp::Outbox.enqueue_and_publish_after_commit!(
        kind: "push",
        payload: { recipient: { type: "coach", id: coach.id }, title: TITLE, body: body,
                   data: { screen: "coach_home", adminUpdate: kind.to_s } }
      )
      true
    end

    def self.recently_sent?(coach, kind)
      OutboxMessage.where(kind: "push")
                   .where("created_at > ?", THROTTLE.ago)
                   .where("payload -> 'recipient' ->> 'id' = ?", coach.id.to_s)
                   .where("payload -> 'data' ->> 'adminUpdate' = ?", kind.to_s)
                   .exists?
    end
    private_class_method :recently_sent?
  end
end
