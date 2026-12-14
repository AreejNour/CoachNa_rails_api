module ProviderApp
  # The owner cancels one open, not-yet-started session. Its bookings keep their status (payments and
  # credits are untouched); each booked client gets a push + in-app notification, a WhatsApp message, and an
  # email when they have one. `cancelled_by` is the provider's GymUser or a CoachNa AdminUser (then the admin id is
  # stored, `cancelled_by_admin` is set and the owner + coach get the admin push). Everything runs in one transaction: the notifications exist only if the cancel did.
  #
  # A session of an academy or private coach can only be cancelled when nobody holds it: with clients in it a new
  # time is chosen instead (SessionReschedule), or the academy gives it to another coach (SessionCoachChange). That
  # goes for CoachNa admins too. The exceptions are `coach_leaving` (cancelling what is left of an academy coach who
  # is about to be removed) and an admin cancelling for a deactivated provider. Gyms cancel as before.
  module SessionCancellation
    MAX_REASON = 300

    # Whether someone holds the session, so that it has to be moved or given away instead.
    def self.new_time_required?(provider:, slot:, by:)
      return false if provider.kind == "gym" || (by.is_a?(AdminUser) && provider.status == "deactivated")

      ProviderApp::MoveClients.bookings(slot).exists?
    end

    # Returns { session:, notified: }. `slot` must already be this provider's.
    def self.call(provider:, slot:, cancelled_by:, reason: nil, coach_leaving: false)
      reason = CoachApp::Input.clean_text(reason.to_s).strip.presence
      raise ApiError.new(400, "reason too long") if reason && reason.length > MAX_REASON

      notified = 0
      SessionSlot.transaction do
        # Same lock order as accepting a request: the request, then the slot row.
        ProviderApp::Replacement.lock_moves!(slot)
        slot.lock!
        raise ApiError.new(409, "session already started") if slot.starts_at <= Time.current
        raise ApiError.new(409, "session not open") unless slot.status == "open"

        owner = provider.gym_users.find_by(is_owner: true)
        if coach_leaving
          raise ApiError.new(422, "not a leaving coach") if provider.kind != "academy" || slot.coach_id.nil? || slot.coach_id == owner&.id
        elsif new_time_required?(provider: provider, slot: slot, by: cancelled_by)
          raise ApiError.new(422, "new time required")
        end

        slot.update!(status: "cancelled", cancelled_coach_leaving: coach_leaving, cancelled_at: Time.current, cancel_reason: reason, cancelled_by: cancelled_by.id,
                           cancelled_by_admin: cancelled_by.is_a?(AdminUser))
        now = Time.current
        ProviderApp::Replacement.close_moves!(slot, actor: cancelled_by, now: now)
        outcomes = ProviderApp::CancelSettlement.call(slot: slot, now: now)
        clients = Client.where(id: slot.bookings.active.select(:client_id)).order(:id).to_a
        clients.each { notify!(_1, slot, provider, reason, outcomes[_1.id]) }
        notified = clients.size
        if cancelled_by.is_a?(AdminUser)
          ProviderApp::AdminActionPush.call(provider: provider, slot: slot, action: :cancelled, already_pushed: [])
        else
          ProviderApp::SessionCoachPush.for_slot!(slot, provider, actor: cancelled_by, type: "session_cancelled",
                                                                  title: { ar: "تم إلغاء الحصة", en: "Session cancelled" })
        end
      end

      owner = provider.gym_users.find_by(is_owner: true)
      slot = SessionSlot.includes(:branch, :coach, bookings: :client).find(slot.id)
      { session: ProviderApp::SessionList.json(slot, owner), notified: notified }
    end

    def self.notify!(client, slot, provider, reason, outcome = nil)
      when_ar = ProviderApp::SessionTimeText.format(slot.starts_at, :ar)
      when_en = ProviderApp::SessionTimeText.format(slot.starts_at, :en)
      kind_ar = slot.kind == "group" ? "الحصة الجماعية" : "الحصة الخاصة"
      kind_en = slot.kind == "group" ? "group session" : "private session"
      body_ar = "تم إلغاء #{kind_ar} يوم #{when_ar} في #{slot.branch.name} مع #{provider.name}."
      body_en = "Your #{kind_en} on #{when_en} at #{slot.branch.name} with #{provider.name} was cancelled."
      if reason
        body_ar += " السبب: #{reason}"
        body_en += " Reason: #{reason}"
      end
      if outcome
        sentence = outcome_sentences(outcome)
        body_ar += " #{sentence[:ar]}"
        body_en += " #{sentence[:en]}"
      end

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: { ar: "تم إلغاء الحصة", en: "Session cancelled" },
                   body: { ar: body_ar, en: body_en }, data: { screen: "training_bookings" } },
        type: "session_cancelled"
      )
      data = { kind: slot.kind == "group" ? "group" : "private", whenAr: when_ar, whenEn: when_en,
               branchName: slot.branch.name, providerName: provider.name }
      data[:reason] = reason if reason
      data[:outcome] = email_outcome(outcome) if outcome
      ProviderApp::SessionWhatsApp.notify!(client, template: "session_cancelled", slot: slot, data: data)
      return if client.email.blank?

      payload = { to: client.email, template: "session_cancelled", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end

    def self.outcome_sentences(outcome)
      if outcome[:type] == "package"
        { ar: arabic_digits("عادت الحصة إلى باقتك: متبقٍ #{outcome[:left]} من #{outcome[:total]}."),
          en: "The session is back in your package: #{outcome[:left]} of #{outcome[:total]} left." }
      else
        egp = egp_text(outcome[:amount_piastres])
        { ar: arabic_digits("سنرد #{egp} جنيه إلى بطاقتك ونرسل لك رسالة عند الانتهاء."),
          en: "We'll refund EGP #{egp} to your card and email you when it's done." }
      end
    end

    def self.email_outcome(outcome)
      if outcome[:type] == "package"
        { type: "package", left: outcome[:left], total: outcome[:total] }
      else
        { type: "refund", amountPiastres: outcome[:amount_piastres] }
      end
    end

    # 25000 -> "250", 12550 -> "125.50".
    def self.egp_text(piastres)
      (piastres % 100).zero? ? (piastres / 100).to_s : Kernel.format("%.2f", piastres / 100.0)
    end

    # Western digits to Arabic-Indic; a decimal point between digits becomes the Arabic separator "٫".
    def self.arabic_digits(text)
      text.gsub(/(?<=\d)\.(?=\d)/, "٫").gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }
    end
  end
end
