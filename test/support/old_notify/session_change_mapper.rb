# TEMPORARY (notification service, Task 10; remove in Task 15): today's code, copied before the switch to Notify,
# so the old-vs-new comparisons (test/notify/session_cancelled_compare_test.rb; given and moved, Task 11a:
# test/notify/session_changed_compare_test.rb) can run the old way.
# Unchanged except the namespace: ProviderApp::OldNotify, so ProviderApp's constants are still found.
module ProviderApp
  module OldNotify
    # What was decided for a session, as rows with the tables' own columns.
    class SessionChangeMapper
      # `coach`: whoever will run it, with their own id also for the owner, whose sessions may carry no coach at all.
      # `session`: its new values, with `id` and `version`; `rule_id`: its weekly time. `others`: the sessions that make room:
      # empty private times (`cancel`), and the one its weekly time has at that start (`release`). `kind`: :given, :moved or :cancelled.
      # When it moves or is cancelled, `answered_by`: who ends the open requests to move it. When it moves, `left`: the bookings that
      # don't come along, and `was`, what they keep showing. When it is cancelled, `booked`: the ids of every booking that was settled.
      Rows = Data.define(:now, :provider_id, :coach, :session, :rule_id, :starts_at, :ends_at, :others, :notifications, :messages,
                         :kind, :answered_by, :left, :was, :booked, :subscriptions, :payments) do
        def initialize(kind: :given, answered_by: nil, left: [], was: nil, booked: [], subscriptions: [], payments: [], **) = super
      end

      class << self
        # `given`: from SessionService. `notices`: from SessionNoticeService.
        def call(change, given, notices) = Rows.new(**shared(change, given, notices))

        # `settled`: from SubscriptionService. `by`: who moved it.
        def moved(change, given, settled, notices, by:)
          Rows.new(**shared(change, given, notices), **settled_rows(settled, by), kind: :moved, was: change.was,
                   left: settled.people.reject(&:moved?).map { { id: _1.booking.id, version: _1.place.version, booked: !_1.paying? } })
        end

        # `by`: who cancelled it.
        def cancelled(change, given, settled, notices, by:)
          Rows.new(**shared(change, given, notices), **settled_rows(settled, by), kind: :cancelled, booked: settled.people.map { _1.booking.id })
        end

        private

        def settled_rows(settled, by)
          { answered_by: (by.id if by.is_a?(GymUser)), payments: settled.payments.map { { id: _1.id, version: _1.version } },
            subscriptions: settled.subscriptions.map { { **_1.to_h.slice(:id, :version, :sessions_used, :status), ends_at: _1.ends_at.utc.iso8601(6) } } }
        end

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
end
