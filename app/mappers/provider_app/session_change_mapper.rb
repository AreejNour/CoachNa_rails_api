module ProviderApp
  # What was decided for a session, as rows with the tables' own columns.
  class SessionChangeMapper
    # `coach`: whoever will run it, with their own id also for the owner, whose sessions may carry no coach at all.
    # `session`: its new values, with `id` and `version`; `rule_id`: its weekly time. `others`: the sessions that make room:
    # empty private times (`cancel`), and the one its weekly time has at that start (`release`). The rest when it moves: `left`,
    # the bookings that don't come along, and `was`, what they keep showing; `answered_by`, who ends the open requests to move it.
    Rows = Data.define(:now, :provider_id, :coach, :session, :rule_id, :starts_at, :ends_at, :others, :notifications, :messages,
                       :moved, :answered_by, :left, :was, :subscriptions, :payments) do
      def initialize(moved: false, answered_by: nil, left: [], was: nil, subscriptions: [], payments: [], **) = super
    end

    class << self
      # `given`: from SessionService. `notices`: from SessionNoticeService.
      def call(change, given, notices) = Rows.new(**shared(change, given, notices))

      # `settled`: from SubscriptionService. `by`: who moved it.
      def moved(change, given, settled, notices, by:)
        Rows.new(**shared(change, given, notices), moved: true, answered_by: (by.id if by.is_a?(GymUser)), was: change.was,
                 left: settled.people.reject(&:moved?).map { { id: _1.booking.id, version: _1.place.version, booked: !_1.paying? } },
                 subscriptions: settled.subscriptions.map { { **_1.to_h.slice(:id, :version, :sessions_used, :status), ends_at: _1.ends_at.utc.iso8601(6) } },
                 payments: settled.payments.map { { id: _1.id, version: _1.version } })
      end

      private

      def shared(change, given, notices)
        notifications, messages = message_rows(notices, change)
        coach = change.runner
        { now: change.now, provider_id: change.provider.id, coach: { id: coach&.id, version: change.runner_version, is_owner: coach.nil? || coach.is_owner },
          session: { id: change.session.id, version: change.version, **given.values }, rule_id: change.session.rule_id, starts_at: change.starts_at, ends_at: change.ends_at,
          others: others(given.cancelled, change.same_weekly_start), notifications: notifications, messages: messages }
      end

      def others(cancelled, same_start)
        rows = cancelled.map { { id: _1.id, version: _1.version, cancel: true, release: _1.id == same_start&.fetch(:id) } }
        same_start.nil? || rows.any? { _1[:release] } ? rows : [ *rows, { **same_start, cancel: false, release: true } ]
      end

      # The push carries the id of its notification. Each message is a moment after the one before, so they keep their order.
      def message_rows(notices, change)
        notifications = notices.map { notification(_1, change.now) if kept?(_1, change) }
        payloads = notices.zip(notifications).flat_map do |notice, row|
          push = { recipient: notice.to, title: notice.title, body: notice.body, data: notice.data, notificationId: row&.fetch(:id) }.compact
          [ [ "push", push ], [ "whatsapp", notice.whatsapp ], [ "email", notice.email ] ].select(&:last)
        end
        messages = payloads.map.with_index { |(kind, payload), i| { id: SecureRandom.uuid, kind: kind, payload: payload, created_at: change.now + Rational(i, 1_000_000) } }
        [ notifications.compact, messages ]
      end

      # A gym's people have no list of notifications.
      def kept?(notice, change) = !(change.gym? && notice.to[:type] == "provider")

      def notification(notice, now)
        { id: SecureRandom.uuid, recipient_type: notice.to[:type], recipient_id: notice.to[:id], type: notice.type, title: notice.title[:ar], title_en: notice.title[:en],
          body: notice.body[:ar], body_en: notice.body[:en], data: notice.data, created_at: now }
      end
    end
  end
end
