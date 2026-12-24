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

        places(rule).each do |place|
          # A moved slot keeps its rule; its original occurrence (rule_starts_at) must not be recreated.
          taken = rule.session_slots.where("starts_at = :t OR rule_starts_at = :t", t: starts_at)
          next if (place ? taken.where(place: place) : taken).exists?

          SessionSlot.find_or_create_by!(rule_id: rule.id, starts_at: starts_at, **(place ? { place: place } : {})) do |slot|
            slot.provider_id  = rule.provider_id
            slot.branch_id    = rule.branch_id
            slot.coach_id     = rule.coach_id
            slot.kind         = rule.kind
            slot.ends_at      = ends_at
            slot.capacity     = capacity
            slot.booked_count = 0
            slot.status       = "open"
            slot.audience     = rule.audience
            slot.sport_id     = rule.sport_id
            slot.assign_attributes(rule.attributes.slice("whole_place", "covered")) # D1; none while the database lacks the columns
            # C: a session of an open time starts undecided (no kind, audience or seats until its first booking).
            slot.assign_attributes(kind: nil, audience: nil, capacity: 0, decided_at: nil) if rule.open?
          end
        end
      end
    end

    # C: the places of each date (1..at_once) once migration 0134 is in; [nil] (the one session, as before) without it.
    def self.places(rule) = OpenTimes.ready? ? (1..rule.at_once).to_a : [ nil ]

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

    # Before changing one weekly time: its upcoming sessions (in id order, as above), then the weekly time itself,
    # so the Node job that adds missing sessions (coaches_api extend-weekly.ts) can't add one for what it was a
    # moment ago: it skips a locked weekly time. It takes no lock we could be waiting behind while holding one it
    # needs: the coach's advisory lock, then the weekly times (skipping locked ones), then only inserts.
    def self.lock_rule!(rule)
      rule.session_slots.upcoming.order(:id).lock.pluck(:id)
      rule.lock!
    end

    # Stops offering these weekly times: what can go goes, and the rest takes no new bookings (settle_kept!).
    def self.stop!(rules, keep_moved: false)
      rules.order(:id).each do |rule|
        lock_rule!(rule)
        purge_future_open(rule, keep_moved: keep_moved)
        rule.update!(published: false)
        settle_kept!(rule, keep_moved: keep_moved)
      end
    end

    # What purge_future_open left, once the weekly time was changed, unpublished or is about to be deleted (`gone`).
    # A session that is still one of its times goes on (and takes bookings again if it was closed); any other is
    # retired. An empty one kept for an old booking gives its place to a new one when it no longer matches.
    # Moved and handed-over sessions are where the owner put them: with `keep_moved` they are left alone when the
    # time stops. Gyms keep every session as it is.
    def self.settle_kept!(rule, gone: false, keep_moved: false)
      return if rule.provider.kind == "gym"

      on = rule.published && !gone
      retiring = []
      rule.session_slots.upcoming.open.order(:id).lock.each do |slot|
        moved = slot.rescheduled_at || slot.coach_changed_at
        next if moved && !on && keep_moved

        if !on || !(moved || on_time?(rule, slot)) then retiring << slot.id
        elsif !moved && slot.booked_count.zero? && !same_session?(rule, slot) then retiring << slot.id
        elsif slot.closed_at && rule.provider.audiences.include?(slot.audience) then slot.update!(closed_at: nil)
        end
      end
      retire!(SessionSlot.where(id: retiring)) if retiring.any?
    end

    # These upcoming sessions (already locked) are not offered any more: one with a client booked or paying keeps
    # its clients and seats but takes nobody new; an empty one is cancelled, and leaves its weekly time so the
    # time can be offered again.
    def self.retire!(slots)
      now = Time.current
      slots.held.where(closed_at: nil).update_all(closed_at: now, updated_at: now)
      slots.where.not(id: slots.held.select(:id)).update_all(status: "cancelled", cancelled_at: now, rule_id: nil, updated_at: now)
    end

    # Whether the session starts when the weekly time does.
    def self.on_time?(rule, slot)
      local = slot.starts_at.in_time_zone(ProviderApp::ScheduleTime::ZONE)
      local.wday == rule.weekday && [ local.hour, local.min ] == [ rule.start_time.hour, rule.start_time.min ]
    end

    def self.same_session?(rule, slot)
      return false unless slot.ends_at - slot.starts_at == session_seconds(rule) && %i[branch_id coach_id].all? { slot[_1] == rule[_1] }
      # C: one of the time's places; in an open time undecided, or decided as the time still allows.
      return false if slot.has_attribute?(:place) && rule.has_attribute?(:at_once) && slot.place > rule.at_once
      return slot.kind.nil? || (rule.kinds.include?(slot.kind) && rule.audiences.include?(slot.audience)) if rule.open?

      %i[kind audience].all? { slot[_1] == rule[_1] }
    end

    # Delete the rule's future, unbooked, open slots (used before regenerating on update/destroy). Never delete one
    # date of a weekly time that stays published: the Node job would add it again. Mark it cancelled.
    # `keep_moved: true` spares slots the owner moved to another time or gave to another coach (so a schedule edit does not undo it).
    def self.purge_future_open(rule, keep_moved: false)
      # A slot with ANY booking row stays: a client-cancelled slot is open and empty, but its cancelled
      # booking (and replacement request) still points at it. settle_kept! then says what becomes of it.
      scope = rule.session_slots.upcoming.open.never_booked.where(booked_count: 0)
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
    private_class_method :build_instant, :session_seconds, :same_session?
  end
end
