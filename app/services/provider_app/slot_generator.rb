module ProviderApp
  # Materialises availability rules into concrete, dated session_slots.
  module SlotGenerator
    WEEKS_AHEAD_DEFAULT = 8

    # Materialise session_slots for a single rule over the next `weeks_ahead` weeks.
    # Idempotent: uses find_or_create_by on the unique index (rule_id, starts_at).
    # Skips any occurrence whose starts_at is in the past.
    # Only published rules produce slots; unpublished rules return immediately.
    def self.materialize_rule(rule, weeks_ahead: WEEKS_AHEAD_DEFAULT)
      return unless rule.published

      today    = ProviderApp::ScheduleTime::ZONE.today
      end_date = today + (weeks_ahead * 7)
      capacity = rule.kind == "group" ? rule.capacity : 1

      (today..end_date).each do |date|
        next unless date.wday == rule.weekday

        starts_at = build_instant(date, rule.start_time)
        ends_at   = starts_at + session_seconds(rule)
        next if starts_at < Time.current
        # A moved slot keeps its rule; its original occurrence (rule_starts_at) must not be recreated.
        next if rule.session_slots.where("starts_at = :t OR rule_starts_at = :t", t: starts_at).exists?

        SessionSlot.find_or_create_by!(rule_id: rule.id, starts_at: starts_at) do |slot|
          slot.provider_id  = rule.provider_id
          slot.branch_id    = rule.branch_id
          slot.coach_id     = rule.coach_id
          slot.kind         = rule.kind
          slot.ends_at      = ends_at
          slot.capacity     = capacity
          slot.booked_count = 0
          slot.status       = "open"
          slot.audience     = rule.audience
          slot.sport        = rule.sport
        end
      end
    end

    # Materialise slots for every published rule owned by the provider.
    def self.materialize_provider(provider, weeks_ahead: WEEKS_AHEAD_DEFAULT)
      provider.availability_rules.where(published: true).each do |rule|
        materialize_rule(rule, weeks_ahead: weeks_ahead)
      end
    end

    # Locks the provider's upcoming slots in id order. A client paying for a whole schedule holds several
    # slots, locked in that order (coaches_api seat-hold.ts), so call this first, inside the transaction,
    # before changing slots of more than one rule: otherwise the two can deadlock.
    def self.lock_upcoming!(provider)
      provider.session_slots.upcoming.order(:id).lock.pluck(:id)
    end

    # Delete the rule's future, unbooked, open slots (used before regenerating on update/destroy).
    # `keep_moved: true` spares slots the owner moved to another time or gave to another coach (so a schedule edit does not undo it).
    def self.purge_future_open(rule, keep_moved: false)
      # A slot with ANY booking row stays: a client-cancelled slot is open and empty, but its cancelled
      # booking (and replacement request) still points at it.
      scope = rule.session_slots.upcoming.open.where(booked_count: 0).where.not(id: Booking.select(:slot_id))
      scope = scope.where(rescheduled_at: nil, coach_changed_at: nil) if keep_moved
      SessionSlot.transaction do
        scope.order(:id).lock.pluck(:id) # in id order, see lock_upcoming!; the delete re-checks every condition
        scope.delete_all
      end
    end

    def self.build_instant(date, time_value)
      ProviderApp::ScheduleTime::ZONE.local(date.year, date.month, date.day, time_value.hour, time_value.min, 0)
    end
    # Wall-clock length of the rule, so a DST jump inside the session cannot shrink or flip it.
    def self.session_seconds(rule)
      (rule.end_time.hour * 3600 + rule.end_time.min * 60) - (rule.start_time.hour * 3600 + rule.start_time.min * 60)
    end
    private_class_method :build_instant, :session_seconds
  end
end
