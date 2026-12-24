module ProviderApp
  # What was decided for a session, as rows with the tables' own columns.
  class SessionChangeMapper
    # `coach`: whoever will run it, with their own id also for the owner, whose sessions may carry no coach at all (a private coach's;
    # `is_owner`: those count as theirs). At an academy no coach is nobody yet (A4): `id` nil, `is_owner` false, on no calendar.
    # `session`: its new values, with `id` and `version`; `rule_id`: its weekly time. `others`: the sessions that make room:
    # empty private times (`cancel`), and the one its weekly time has at that start (`release`). `kind`: :given, :moved or :cancelled.
    # When it moves or is cancelled, `answered_by`: who ends the open requests to move it. When it moves, `left`: the bookings that
    # don't come along, and `was`, what they keep showing. When it is cancelled, `booked`: the ids of every booking that was settled.
    Rows = Data.define(:now, :provider_id, :coach, :session, :rule_id, :starts_at, :ends_at, :others, :notifications, :messages,
                       :kind, :answered_by, :left, :was, :booked, :subscriptions, :payments, :shares) do
      def initialize(kind: :given, answered_by: nil, left: [], was: nil, booked: [], subscriptions: [], payments: [], shares: [], **) = super
    end

    class << self
      # `given`: from SessionService. `requests`: notification requests from SessionNoticeService, saved as `notify` outbox rows.
      def call(change, given, requests) = Rows.new(**shared(change, given, requests))

      # `settled`: from SubscriptionService. `by`: who moved it.
      def moved(change, given, settled, requests, by:)
        Rows.new(**shared(change, given, requests), **settled_rows(settled, by), kind: :moved, was: change.was,
                 left: settled.people.reject(&:moved?).map { { id: _1.booking.id, version: _1.place.version, booked: !_1.paying? } })
      end

      # `by`: who cancelled it.
      def cancelled(change, given, settled, requests, by:)
        Rows.new(**shared(change, given, requests), **settled_rows(settled, by), kind: :cancelled, booked: settled.people.map { _1.booking.id })
      end

      private

      def settled_rows(settled, by)
        own, shares = settled.payments.partition { !_1.share }
        { answered_by: (by.id if by.is_a?(GymUser)), payments: own.map { { id: _1.id, version: _1.version } },
          shares: shares.map { { id: _1.id, version: _1.version } },
          subscriptions: settled.subscriptions.map { { **_1.to_h.slice(:id, :version, :sessions_used, :status), ends_at: _1.ends_at.utc.iso8601(6) } } }
      end

      def shared(change, given, requests)
        coach = change.runner
        { now: change.now, provider_id: change.provider.id, coach: { id: coach&.id, version: change.runner_version, is_owner: change.provider.kind != "academy" && (coach.nil? || coach.is_owner) },
          session: { id: change.session.id, version: change.version, **given.values }, rule_id: change.session.rule_id, starts_at: change.starts_at, ends_at: change.ends_at,
          others: others(given.cancelled, change.same_weekly_start), notifications: [], messages: messages(requests, change.now) }
      end

      def others(cancelled, same_start)
        rows = cancelled.map { { id: _1.id, version: _1.version, cancel: true, release: _1.id == same_start&.fetch(:id) } }
        same_start.nil? || rows.any? { _1[:release] } ? rows : [ *rows, { **same_start, cancel: false, release: true } ]
      end

      # Each a moment after the one before, so they keep their order; staff told about the same session know each other (Notify.rows).
      def messages(requests, now) = Notify.rows(requests, at: now)
    end
  end
end
