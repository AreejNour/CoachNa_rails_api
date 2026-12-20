module ProviderApp
  # "Cancel and choose a new time": the owner moves one open, not-yet-started session to a new time (same
  # length, same seats), and can change its coach or branch with it. The session and its bookings stay, so
  # clients move with it automatically. Someone who can't come then leaves it and is asked to choose a time
  # (MoveClients). Everyone gets a push + in-app notification and a WhatsApp message, and an email when they have
  # one. Everything runs in one transaction: the notifications exist only if the move did.
  # `moved_by` is the provider's GymUser or a CoachNa AdminUser (then `rescheduled_by_admin` is set and the
  # owner + coach get the admin push instead of the plain coach push).
  # The slot keeps its rule; `rule_starts_at` remembers the rule occurrence it came from so the weekly
  # generator does not bring the old time back.
  # Gyms keep their own rules: an hour's notice, everyone moves, every open session takes its hour.
  module SessionReschedule
    MAX_NOTE = 300
    MIN_LEAD = 1.hour
    # With clients in the session: time to read the message before it starts.
    CLIENT_LEAD = 24.hours
    WINDOW = 30.days
    KEEP = :keep

    Place = Struct.new(:coach, :coach_id, :branch, keyword_init: true)

    # Returns { session:, notified:, clients: [{ id:, name:, moved: }] }. `slot` must already be this provider's.
    # `coach_id` is a gym user's id (the owner's own for the owner), `branch_id` a branch's; KEEP leaves them.
    def self.call(provider:, slot:, moved_by:, starts_at:, note: nil, coach_id: KEEP, branch_id: KEEP)
      note = CoachApp::Input.clean_text(note.to_s).strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      new_start = parse_time(starts_at)
      gym = provider.kind == "gym"
      notified = 0
      people = []
      SessionSlot.transaction do
        ProviderApp::Replacement.lock_moves!(slot) # before the slot, as when accepting one
        to = place(provider, slot, coach_id, branch_id)
        was_at = [ slot.coach_id, slot.branch_id, slot.ends_at - slot.starts_at ]
        new_end = new_start + (slot.ends_at - slot.starts_at)
        ProviderApp::CoachCalendar.lock!(provider, to.coach_id, slot, new_start, new_end)
        now = Time.current
        raise ApiError.new(409, "session already started") if slot.starts_at <= now
        # Moved or handed over between our reading it and locking it: the caller looks again.
        raise ApiError.new(409, "session not open") if slot.status != "open" || [ slot.coach_id, slot.branch_id, slot.ends_at - slot.starts_at ] != was_at

        check_time!(provider, slot, new_start, now)
        ProviderApp::CoachCalendar.claim!(provider, to.coach_id, slot, new_start, new_end, now: now)

        old_coach = ProviderApp::SessionCoachPush.coach_of(slot, provider)
        was = { startsAt: slot.starts_at.iso8601, endsAt: slot.ends_at.iso8601, branchId: slot.branch_id, branchName: slot.branch.name,
                coachName: old_coach&.name }
        old_start = slot.starts_at
        people = gym ? ProviderApp::MoveClients.bookings(slot).map { ProviderApp::MoveClients::Person.new(booking: _1) } : ProviderApp::MoveClients.settle!(slot, new_start, new_end, was: was, now: now)

        new_coach = to.coach if to.coach&.id != old_coach&.id
        new_branch = to.branch if to.branch.id != slot.branch_id
        slot.rule_starts_at = old_start if slot.rule_id && slot.rule_starts_at.nil?
        if new_coach
          slot.assign_attributes(coach_id: to.coach_id, coach_changed_at: now, coach_changed_from_name: old_coach&.name, coach_change_note: nil,
                                 coach_changed_by: moved_by.id, coach_changed_by_admin: moved_by.is_a?(AdminUser))
        end
        slot.reopen_if_offered
        slot.update!(starts_at: new_start, ends_at: new_end, branch: to.branch, rescheduled_at: now, rescheduled_from: old_start,
                     rescheduled_by: moved_by.id, rescheduled_by_admin: moved_by.is_a?(AdminUser), reschedule_note: note)

        ProviderApp::MoveClients.extend_single!(people.select(&:moved?).map { _1.booking.subscription_id }, new_end) unless gym
        ProviderApp::Replacement.close_moves!(slot, actor: moved_by, now: now)

        # The answers were for the old time: clients are asked again, with all the reminders of the new one.
        slot.bookings.where(status: ProviderApp::MoveClients::HOLDING)
            .update_all(coming: nil, coming_answered_at: nil, confirm_first_reminded_at: nil, confirm_day_reminded_at: nil, confirm_reminded_at: nil)

        notified = tell_clients!(people, slot, provider, was, note, new_coach: new_coach, new_branch: new_branch)
        tell_staff!(slot, provider, moved_by, old_coach, new_coach)
      end

      owner = provider.gym_users.find_by(is_owner: true)
      slot = SessionSlot.includes(:branch, :coach, bookings: %i[client child]).find(slot.id)
      { session: ProviderApp::SessionList.json(slot, owner), notified: notified,
        clients: people.map { { id: _1.booking.id, name: ProviderApp::Attendee.first_name(_1.booking), moved: _1.moved? } } }
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "coach busy")
    end

    # What a new time would mean, before sending it: how many move and how many can't. Raises what `call` would.
    def self.check(provider:, slot:, starts_at:, coach_id: KEEP, branch_id: KEEP)
      new_start = parse_time(starts_at)
      new_end = new_start + (slot.ends_at - slot.starts_at)
      raise ApiError.new(409, "session already started") if slot.starts_at <= Time.current
      raise ApiError.new(409, "session not open") unless slot.status == "open"

      to = place(provider, slot, coach_id, branch_id)
      check_time!(provider, slot, new_start, Time.current)
      busy = ProviderApp::CoachCalendar.clash(provider, to.coach_id, new_start, new_end, except: slot)
      raise busy_error(busy) if busy

      people = provider.kind == "gym" ? ProviderApp::MoveClients.bookings(slot).map { ProviderApp::MoveClients::Person.new(booking: _1) } : ProviderApp::MoveClients.look(slot, new_start, new_end)
      { moving: people.count(&:moved?), packageEnds: people.count { _1.why == "package_ends" }, busy: people.count { _1.why == "busy" },
        refunds: people.count { !_1.moved? && _1.single } }
    end

    # When the coach (the session's own, or another) isn't free, from now to 30 days ahead, by start.
    def self.busy(slot:, coach_id: KEEP)
      provider = slot.provider
      to = place(provider, slot, coach_id, KEEP)
      ProviderApp::CoachCalendar.taken(provider, to.coach_id, except: slot)
                                .where(starts_at: Time.current..(Time.current + WINDOW)).includes(:branch).order(:starts_at, :id).map do |other|
        { startsAt: other.starts_at.iso8601, endsAt: other.ends_at.iso8601, branchName: other.branch.name }
      end
    end

    # The coach and branch asked for. Another coach must coach here and teach the session's sport; any of the
    # provider's active branches will do, also one the coach doesn't usually work at.
    def self.place(provider, slot, coach_id, branch_id)
      owner = provider.gym_users.find_by(is_owner: true)
      current = slot.coach_id ? provider.gym_users.find_by(id: slot.coach_id) : owner
      coach = current
      if coach_id != KEEP && coach_id.to_s != current&.id
        raise ApiError.new(400, "invalid coach") unless provider.kind == "academy"

        coach = ProviderApp::SessionCoachChange.candidate_scope(provider, slot, current).find_by(id: coach_id.to_s.presence) ||
                raise(ApiError.new(400, "invalid coach"))
      end
      branch = slot.branch
      if branch_id != KEEP && branch_id.to_s != slot.branch_id
        branch = provider.branches.active.find_by(id: branch_id.to_s.presence) || raise(ApiError.new(400, "branch not found"))
      end
      Place.new(coach: coach, coach_id: coach&.id == current&.id ? slot.coach_id : (coach.id unless coach.is_owner), branch: branch)
    end
    private_class_method :place

    def self.check_time!(provider, slot, new_start, now)
      lead = provider.kind != "gym" && ProviderApp::MoveClients.bookings(slot).exists? ? CLIENT_LEAD : MIN_LEAD
      raise ApiError.new(400, "invalid time") if new_start < now + lead || new_start > now + WINDOW || new_start == slot.starts_at
    end
    private_class_method :check_time!

    # The provider's other open slots for the slot's coach (NULL coach and the owner are the same person).
    def self.coach_slots(slot) = ProviderApp::CoachCalendar.slots(slot.provider, slot.coach_id, except: slot)

    def self.parse_time(value)
      raise ArgumentError unless value.to_s.match?(/(Z|[+-]\d\d:\d\d)\z/i) # a zone is required

      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise ApiError.new(400, "invalid time")
    end

    def self.busy_error(clash)
      ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch.name })
    end

    # One message a client, also when they booked for themself and a child: the new time if any of them moved,
    # and what to do about those who couldn't. Returns how many clients were told.
    def self.tell_clients!(people, slot, provider, was, note, new_coach:, new_branch:)
      by_client = people.group_by { _1.booking.client_id }.sort
      by_client.each do |_, mine|
        client = mine.first.booking.client
        moved, left = mine.partition(&:moved?)
        notify!(client, slot, provider, was, note, new_coach: new_coach, new_branch: new_branch, booking_id: booked_id(moved)) if moved.any?
        ProviderApp::ChooseTimeNotice.call(client, left, slot, provider, was, note) if left.any?
      end
      by_client.size
    end
    private_class_method :tell_clients!

    # The booking a tap on the notice opens; none while it is only a held seat, which the client doesn't see as a session.
    def self.booked_id(people) = people.map(&:booking).find { _1.status == "booked" }&.id
    private_class_method :booked_id

    def self.tell_staff!(slot, provider, moved_by, old_coach, new_coach)
      ProviderApp::SessionCoachChange.push_coaches!(slot, new_coach, old_coach, moved_by) if new_coach
      if moved_by.is_a?(AdminUser)
        ProviderApp::AdminActionPush.call(provider: provider, slot: slot, action: :rescheduled, already_pushed: new_coach ? [ new_coach.id, old_coach&.id ].compact : [])
      elsif !new_coach
        ProviderApp::SessionCoachPush.for_slot!(slot, provider, actor: moved_by, type: "session_rescheduled",
                                                                title: { ar: "تم تغيير موعد الحصة", en: "Session time changed" })
      end
    end
    private_class_method :tell_staff!

    def self.notify!(client, slot, provider, was, note, new_coach: nil, new_branch: nil, booking_id: nil)
      old_start = Time.iso8601(was[:startsAt])
      old_ar = ProviderApp::SessionTimeText.format(old_start, :ar)
      old_en = ProviderApp::SessionTimeText.format(old_start, :en)
      new_ar = ProviderApp::SessionTimeText.format(slot.starts_at, :ar)
      new_en = ProviderApp::SessionTimeText.format(slot.starts_at, :en)
      group = slot.kind == "group"
      kind_ar = group ? "الحصة الجماعية" : "الحصة الخاصة"
      kind_en = group ? "group session" : "private session"
      body_ar = "تم تغيير موعد #{kind_ar} في #{was[:branchName]} مع #{provider.name} من #{old_ar} إلى #{new_ar}."
      body_en = "Your #{kind_en} at #{was[:branchName]} with #{provider.name} moved from #{old_en} to #{new_en}."
      if new_branch
        body_ar += " المكان الآن: #{new_branch.name}."
        body_en += " It is now at #{new_branch.name}."
      end
      if new_coach
        body_ar += " المدرب الآن: #{new_coach.name}."
        body_en += " Your coach is now #{new_coach.name}."
      end
      if note
        body_ar += " ملاحظة: #{note}"
        body_en += " Note: #{note}"
      end

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: { ar: "تم تغيير موعد الحصة", en: "Session time changed" },
                   body: { ar: body_ar, en: body_en }, data: { screen: "training_bookings", bookingId: booking_id }.compact },
        type: "session_rescheduled"
      )
      data = { kind: group ? "group" : "private", branchName: was[:branchName], providerName: provider.name,
               oldWhenAr: old_ar, oldWhenEn: old_en, newWhenAr: new_ar, newWhenEn: new_en }
      data[:newBranchName] = new_branch.name if new_branch
      data[:newCoachName] = new_coach.name if new_coach
      data[:note] = note if note
      ProviderApp::SessionWhatsApp.notify!(client, template: "session_rescheduled", slot: slot, data: data)
      return if client.email.blank?

      payload = { to: client.email, template: "session_rescheduled", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end
  end
end
