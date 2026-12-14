module ProviderApp
  # The owner moves one open, not-yet-started session to a new time (same length, branch, coach, capacity
  # and bookings). Booked and pending-payment clients get a push + in-app notification, a WhatsApp message,
  # and an email when they have one. Everything runs in one transaction: the notifications exist only if the move did.
  # `moved_by` is the provider's GymUser or a CoachNa AdminUser (then `rescheduled_by_admin` is set and the
  # owner + coach get the admin push instead of the plain coach push).
  # The slot keeps its rule; `rule_starts_at` remembers the rule occurrence it came from so the weekly
  # generator does not bring the old time back.
  module SessionReschedule
    MAX_NOTE = 300
    MIN_LEAD = 1.hour
    WINDOW = 30.days

    # Returns { session:, notified: }. `slot` must already be this provider's.
    def self.call(provider:, slot:, moved_by:, starts_at:, note: nil)
      note = CoachApp::Input.clean_text(note.to_s).strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      new_start = parse_time(starts_at)
      now = Time.current
      raise ApiError.new(400, "invalid time") if new_start < now + MIN_LEAD || new_start > now + WINDOW

      notified = 0
      SessionSlot.transaction do
        ProviderApp::Replacement.lock_moves!(slot) # before the slot, as when accepting one
        slot.lock!
        raise ApiError.new(409, "session already started") if slot.starts_at <= now
        raise ApiError.new(409, "session not open") unless slot.status == "open"
        raise ApiError.new(400, "invalid time") if new_start == slot.starts_at

        new_end = new_start + (slot.ends_at - slot.starts_at)
        clash = coach_slots(slot).where("starts_at < ? AND ends_at > ?", new_end, new_start).order(:starts_at).first
        raise busy_error(clash) if clash

        old_start = slot.starts_at
        slot.rule_starts_at = old_start if slot.rule_id && slot.rule_starts_at.nil?
        slot.update!(starts_at: new_start, ends_at: new_end, rescheduled_at: now, rescheduled_from: old_start,
                     rescheduled_by: moved_by.id, rescheduled_by_admin: moved_by.is_a?(AdminUser), reschedule_note: note)

        ProviderApp::Replacement.close_moves!(slot, actor: moved_by, now: now)

        # The answers were for the old time: clear them so clients are asked again for the new one.
        slot.bookings.where(status: %w[booked pending_payment])
            .update_all(coming: nil, coming_answered_at: nil, confirm_reminded_at: nil)

        client_ids = slot.bookings.where(status: %w[booked pending_payment]).select(:client_id)
        clients = Client.where(id: client_ids).order(:id).to_a
        clients.each { notify!(_1, slot, provider, old_start, note) }
        notified = clients.size
        if moved_by.is_a?(AdminUser)
          ProviderApp::AdminActionPush.call(provider: provider, slot: slot, action: :rescheduled, already_pushed: [])
        else
          ProviderApp::SessionCoachPush.for_slot!(slot, provider, actor: moved_by, type: "session_rescheduled",
                                                                  title: { ar: "تم تغيير موعد الحصة", en: "Session time changed" })
        end
      end

      owner = provider.gym_users.find_by(is_owner: true)
      slot = SessionSlot.includes(:branch, :coach, bookings: :client).find(slot.id)
      { session: ProviderApp::SessionList.json(slot, owner), notified: notified }
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "coach busy")
    end

    # The same coach's other open sessions from now to 30 days ahead, by start.
    def self.busy(slot:)
      coach_slots(slot).where(starts_at: Time.current..(Time.current + WINDOW)).includes(:branch).order(:starts_at, :id).map do |other|
        { startsAt: other.starts_at.iso8601, endsAt: other.ends_at.iso8601, branchName: other.branch.name }
      end
    end

    # The provider's other open slots for the slot's coach (NULL coach and the owner are the same person).
    def self.coach_slots(slot)
      owner = slot.provider.gym_users.find_by(is_owner: true)
      scope = SessionSlot.where(provider_id: slot.provider_id, status: "open").where.not(id: slot.id)
      if slot.coach_id.nil? || slot.coach_id == owner&.id
        scope.where(coach_id: [ nil, owner&.id ])
      else
        scope.where(coach_id: slot.coach_id)
      end
    end

    def self.parse_time(value)
      raise ArgumentError unless value.to_s.match?(/(Z|[+-]\d\d:\d\d)\z/i) # a zone is required

      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise ApiError.new(400, "invalid time")
    end

    def self.busy_error(clash)
      ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch.name })
    end

    def self.notify!(client, slot, provider, old_start, note)
      old_ar = ProviderApp::SessionTimeText.format(old_start, :ar)
      old_en = ProviderApp::SessionTimeText.format(old_start, :en)
      new_ar = ProviderApp::SessionTimeText.format(slot.starts_at, :ar)
      new_en = ProviderApp::SessionTimeText.format(slot.starts_at, :en)
      group = slot.kind == "group"
      kind_ar = group ? "الحصة الجماعية" : "الحصة الخاصة"
      kind_en = group ? "group session" : "private session"
      body_ar = "تم تغيير موعد #{kind_ar} في #{slot.branch.name} مع #{provider.name} من #{old_ar} إلى #{new_ar}."
      body_en = "Your #{kind_en} at #{slot.branch.name} with #{provider.name} moved from #{old_en} to #{new_en}."
      if note
        body_ar += " ملاحظة: #{note}"
        body_en += " Note: #{note}"
      end

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: { ar: "تم تغيير موعد الحصة", en: "Session time changed" },
                   body: { ar: body_ar, en: body_en }, data: { screen: "training_bookings" } },
        type: "session_rescheduled"
      )
      data = { kind: group ? "group" : "private", branchName: slot.branch.name, providerName: provider.name,
               oldWhenAr: old_ar, oldWhenEn: old_en, newWhenAr: new_ar, newWhenEn: new_en }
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
