module ProviderApp
  # What was decided for a session, as rows with the tables' own columns.
  class SessionChangeMapper
    # `coach`: the new one, with their own id also for the owner, whose sessions may carry no coach at all.
    # `session`: its new values, with `id` and `version`; `cancel`: the empty private times that go, the same way.
    Rows = Data.define(:now, :provider_id, :coach, :session, :starts_at, :ends_at, :cancel, :notifications, :messages)

    # `given`: from SessionService. `notices`: from SessionNoticeService.
    def self.call(change, given, notices)
      notifications, messages = message_rows(notices, change.now)
      Rows.new(now: change.now, provider_id: change.provider.id, coach: { id: change.new_coach.id, version: change.new_coach_version, is_owner: change.new_coach.is_owner },
               session: { id: change.session.id, version: change.version, **given.values }, starts_at: change.session.starts_at, ends_at: change.session.ends_at,
               cancel: given.cancelled.map { { id: _1.id, version: _1.version } }, notifications: notifications, messages: messages)
    end

    # The push carries the id of its notification. Each message is a moment after the one before, so they keep their order.
    def self.message_rows(notices, now)
      notifications = notices.map do |notice|
        { id: SecureRandom.uuid, recipient_type: notice.to[:type], recipient_id: notice.to[:id], type: notice.type, title: notice.title[:ar], title_en: notice.title[:en],
          body: notice.body[:ar], body_en: notice.body[:en], data: notice.data, created_at: now }
      end
      payloads = notices.zip(notifications).flat_map do |notice, row|
        push = { recipient: notice.to, title: notice.title, body: notice.body, data: notice.data, notificationId: row[:id] }
        [ [ "push", push ], [ "whatsapp", notice.whatsapp ], [ "email", notice.email ] ].select(&:last)
      end
      messages = payloads.map.with_index { |(kind, payload), i| { id: SecureRandom.uuid, kind: kind, payload: payload, created_at: now + Rational(i, 1_000_000) } }
      [ notifications, messages ]
    end
    private_class_method :message_rows
  end
end
