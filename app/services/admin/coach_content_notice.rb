module Admin
  # Tells a coach that an admin changed their packages or intake questions. At most one push per
  # coach per kind per THROTTLE, so a run of edits sends a single notification.
  module CoachContentNotice
    THROTTLE = 10.minutes
    BODIES = {
      packages: "CoachNa updated your packages",
      intake: "CoachNa updated your intake questions"
    }.freeze

    # Returns true when a push was queued, false when throttled.
    def self.notify!(coach, kind)
      body = BODIES.fetch(kind)
      return false if recently_sent?(coach, body)

      CoachApp::Outbox.enqueue_and_publish_after_commit!(
        kind: "push",
        payload: { recipient: { type: "coach", id: coach.id }, title: "CoachNa", body: body,
                   data: { screen: "coach_home" } }
      )
      true
    end

    def self.recently_sent?(coach, body)
      OutboxMessage.where(kind: "push")
                   .where("created_at > ?", THROTTLE.ago)
                   .where("payload -> 'recipient' ->> 'id' = ?", coach.id.to_s)
                   .where("payload ->> 'body' = ?", body)
                   .exists?
    end
    private_class_method :recently_sent?
  end
end
