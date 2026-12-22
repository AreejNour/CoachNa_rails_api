module ProviderApp
  # A session marked finished, as rows with the tables' own columns.
  class FinishSessionMapper
    # `session`: its id, the version it was read at and its new values. `notifications`, `messages`: for CoachApp::Outbox.save_all!.
    Rows = Data.define(:now, :session, :notifications, :messages)

    # `finish`: a FinishSessionDto. `planned`: from SessionFinishService#plan.
    def self.call(finish, planned)
      now = finish.now
      notifications = planned.notices.map do |notice|
        { id: SecureRandom.uuid, recipient_type: notice.to[:type], recipient_id: notice.to[:id], type: notice.type, title: notice.title[:ar],
          title_en: notice.title[:en], body: notice.body[:ar], body_en: notice.body[:en], data: notice.data, created_at: now }
      end
      # The push carries the id of its notification; each a moment after the one before, so they keep their order.
      messages = planned.notices.zip(notifications).map.with_index do |(notice, row), i|
        { id: SecureRandom.uuid, kind: "push", created_at: now + Rational(i, 1_000_000),
          payload: { recipient: notice.to, title: notice.title, body: notice.body, data: notice.data, notificationId: row[:id] } }
      end
      Rows.new(now: now, session: { id: finish.session.id, version: finish.version, finished_at: now, finished_by: planned.by },
               notifications: notifications, messages: messages)
    end
  end
end
