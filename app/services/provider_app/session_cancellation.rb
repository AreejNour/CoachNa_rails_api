module ProviderApp
  # The owner cancels one open, not-yet-started session. Its bookings keep their status (payments and
  # credits are untouched); each booked client gets a push + in-app notification, and an email when
  # they have one. Everything runs in one transaction: the notifications exist only if the cancel did.
  module SessionCancellation
    MAX_REASON = 300
    AR_DAYS = %w[الأحد الاثنين الثلاثاء الأربعاء الخميس الجمعة السبت].freeze
    AR_MONTHS = %w[يناير فبراير مارس أبريل مايو يونيو يوليو أغسطس سبتمبر أكتوبر نوفمبر ديسمبر].freeze
    AR_DIGITS = "٠١٢٣٤٥٦٧٨٩".chars.freeze

    # Returns { session:, notified: }. `slot` must already be this provider's.
    def self.call(provider:, slot:, cancelled_by:, reason: nil)
      reason = reason.to_s.strip.presence
      raise ApiError.new(400, "reason too long") if reason && reason.length > MAX_REASON

      notified = 0
      SessionSlot.transaction do
        slot.lock!
        raise ApiError.new(409, "session already started") if slot.starts_at <= Time.current
        raise ApiError.new(409, "session not open") unless slot.status == "open"

        slot.update!(status: "cancelled", cancelled_at: Time.current, cancel_reason: reason, cancelled_by: cancelled_by.id)
        clients = Client.where(id: slot.bookings.active.select(:client_id)).order(:id).to_a
        clients.each { notify!(_1, slot, provider, reason) }
        notified = clients.size
      end

      owner = provider.gym_users.find_by(is_owner: true)
      slot = SessionSlot.includes(:branch, :coach, bookings: :client).find(slot.id)
      { session: ProviderApp::SessionList.json(slot, owner), notified: notified }
    end

    def self.notify!(client, slot, provider, reason)
      when_ar = format_when(slot.starts_at, :ar)
      when_en = format_when(slot.starts_at, :en)
      kind_ar = slot.kind == "group" ? "الحصة الجماعية" : "الحصة الخاصة"
      kind_en = slot.kind == "group" ? "group session" : "private session"
      body_ar = "تم إلغاء #{kind_ar} يوم #{when_ar} في #{slot.branch.name} مع #{provider.name}."
      body_en = "Your #{kind_en} on #{when_en} at #{slot.branch.name} with #{provider.name} was cancelled."
      if reason
        body_ar += " السبب: #{reason}"
        body_en += " Reason: #{reason}"
      end

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: { ar: "تم إلغاء الحصة", en: "Session cancelled" },
                   body: { ar: body_ar, en: body_en }, data: { screen: "training_bookings" } },
        type: "session_cancelled"
      )
      return if client.email.blank?

      data = { kind: slot.kind == "group" ? "group" : "private", whenAr: when_ar, whenEn: when_en,
               branchName: slot.branch.name, providerName: provider.name }
      data[:reason] = reason if reason
      payload = { to: client.email, template: "session_cancelled", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end

    # Cairo wall-clock: «الأحد ١٣ ديسمبر، ٥:٠٠ م» / "Sun 13 Dec, 5:00 PM".
    def self.format_when(time, language)
      t = time.in_time_zone(ProviderApp::ScheduleTime::ZONE)
      hour12 = t.hour % 12 == 0 ? 12 : t.hour % 12
      clock = format("%d:%02d", hour12, t.min)
      if language == :ar
        text = "#{AR_DAYS[t.wday]} #{t.day} #{AR_MONTHS[t.month - 1]}، #{clock} #{t.hour < 12 ? 'ص' : 'م'}"
        text.gsub(/\d/) { AR_DIGITS[_1.to_i] }
      else
        "#{t.strftime('%a')} #{t.day} #{t.strftime('%b')}, #{clock} #{t.hour < 12 ? 'AM' : 'PM'}"
      end
    end
  end
end
