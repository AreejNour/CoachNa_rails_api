module ProviderApp
  # The pushes for a replacement request's events. Same payloads and copy as the Node API's
  # `replacementNotify` (src/training/replacement.ts) so both apps show the same thing; the time text is
  # SessionTimeText's Cairo time with Arabic digits. Staff get a push only ({screen: "provider_sessions"});
  # the client gets an in-app row plus the push ({screen: "training_bookings"}). Written through
  # CoachApp::Outbox.push!, which publishes after the outermost commit.
  #  - staff_proposed: the client; accepted / declined: the side that asked; withdrawn: the side that was
  #    asked; expired: both sides.
  # (client_cancelled is the Node API's: a client cancels there.)
  module ReplacementNotify
    TYPES = {
      "staff_proposed" => "session_replacement_proposed", "accepted" => "session_replacement_accepted",
      "declined" => "session_replacement_declined", "withdrawn" => "session_replacement_withdrawn",
      "expired" => "session_replacement_expired"
    }.freeze

    # `settlement`: for a staff cancel whose proposal ended unaccepted, what CancelSettlement gave back
    # ({type: "package", left:, total:} or {type: "refund", amount_piastres:}, or nil); the client's text then
    # carries the same outcome sentence as a normal staff cancel, and the cancelled email goes out.
    def self.call(event, request, settlement: nil)
      booking = request.booking
      slot = booking.slot
      provider = slot.provider
      client = booking.client
      handler = slot.coach_id ? provider.gym_users.find_by(id: slot.coach_id) : provider.gym_users.find_by(is_owner: true)
      facts = {
        who: handler&.name.to_s.split.first.presence || provider.name, first: client.full_name.to_s.split.first.to_s,
        place: place(event, request, slot), move: request.move?, old: times(slot.starts_at), new: times(request.starts_at),
        note: request.note
      }
      requester = request.requested_by_type
      tell_staff = event == "expired" || (event == "accepted" && requester == "staff") ||
                   (event == "declined" && requester == "staff") || (event == "withdrawn" && requester == "client")
      tell_client = %w[staff_proposed expired].include?(event) || (event == "accepted" && requester == "client") ||
                    (event == "declined" && requester == "client") || (event == "withdrawn" && requester == "staff")

      if tell_staff && (text = to_staff(event, facts))
        staff_recipients(slot, provider, requester == "staff" ? request.requested_by_id : nil).each do |gym_user_id|
          CoachApp::Outbox.push!(payload: { recipient: { type: "provider", id: gym_user_id }, **text, data: { screen: "provider_sessions" } },
                                 type: TYPES.fetch(event))
        end
      end
      deferred_cancel = request.cancel_kind == "staff" && %w[declined expired withdrawn].include?(event)
      client_text = tell_client ? to_client(event, facts) : nil
      if client_text
        if deferred_cancel && settlement
          sentence = ProviderApp::SessionCancellation.outcome_sentences(settlement)
          client_text = { title: client_text[:title], body: { ar: "#{client_text[:body][:ar]} #{sentence[:ar]}", en: "#{client_text[:body][:en]} #{sentence[:en]}" } }
        end
        CoachApp::Outbox.push!(payload: { recipient: { type: "client", id: client.id }, **client_text, data: { screen: "training_bookings" } },
                               type: TYPES.fetch(event))
      end
      send_cancelled_email(client, slot, provider, facts, settlement) if deferred_cancel
    end

    # The deferred staff cancel's "session cancelled" email, the same payload SessionCancellation.notify! sends.
    def self.send_cancelled_email(client, slot, provider, facts, settlement)
      return if client.email.blank? || slot.branch.nil?

      data = { kind: "private", whenAr: facts[:old][:ar], whenEn: facts[:old][:en], branchName: slot.branch.name, providerName: provider.name }
      data[:reason] = slot.cancel_reason if slot.cancel_reason.present?
      data[:outcome] = ProviderApp::SessionCancellation.email_outcome(settlement) if settlement
      payload = { to: client.email, template: "session_cancelled", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end

    # The branch: the new session's once accepted (a coach may work in several).
    def self.place(event, request, slot)
      slot = Booking.find(request.new_booking_id).slot if event == "accepted" && request.new_booking_id
      slot.branch ? " · #{slot.branch.name}" : ""
    end

    def self.times(time)
      { ar: ProviderApp::SessionTimeText.format(time, :ar), en: ProviderApp::SessionTimeText.format(time, :en) }
    end

    # The slot's coach, or the owner when it has none, plus `also_id` (the gym user who proposed the new
    # time, when staff did): deduped, removed users skipped.
    def self.staff_recipients(slot, provider, also_id = nil)
      owner = provider.gym_users.find_by(is_owner: true)
      ids = [ slot.coach_id || owner&.id, also_id ].compact.uniq
      provider.gym_users.where(id: ids).where.not(status: "removed").pluck(:id)
    end

    def self.note(facts, lang)
      return "" if facts[:note].blank?

      lang == :ar ? " ملاحظة: #{facts[:note]}" : " Note: #{facts[:note]}"
    end

    # Where a request that was not accepted leaves the session.
    def self.still(facts, lang)
      return lang == :ar ? "حصتك باقية في موعدها: #{facts[:old][:ar]}." : "Your session stays on #{facts[:old][:en]}." if facts[:move]

      lang == :ar ? "تم إلغاء الحصة." : "The session stays cancelled."
    end

    def self.to_staff(event, f)
      c = f[:first].presence
      case event
      when "accepted"
        { title: { ar: "تم قبول الموعد الجديد", en: "New time accepted" },
          body: { ar: "#{c || 'العميل'} قبل الموعد الجديد: #{f[:new][:ar]}#{f[:place]}.",
                  en: "#{c || 'The client'} accepted the new time: #{f[:new][:en]}#{f[:place]}." } }
      when "declined"
        { title: { ar: "تم رفض الموعد الجديد", en: "New time declined" },
          body: { ar: "#{c || 'العميل'} رفض الموعد #{f[:new][:ar]}.", en: "#{c || 'The client'} declined #{f[:new][:en]}." } }
      when "withdrawn"
        { title: { ar: "تم سحب الموعد المقترح", en: "Proposed time withdrawn" },
          body: { ar: "#{c || 'العميل'} سحب الموعد #{f[:new][:ar]}.", en: "#{c || 'The client'} withdrew #{f[:new][:en]}." } }
      when "expired"
        { title: { ar: "انتهت مهلة الموعد المقترح", en: "Proposed time expired" },
          body: { ar: "لم يتم الرد على الموعد #{f[:new][:ar]}.", en: "Nobody answered #{f[:new][:en]}." } }
      end
    end

    def self.to_client(event, f)
      who = f[:who]
      case event
      when "staff_proposed"
        { title: { ar: "موعد جديد مقترح لحصتك", en: "A new time for your session" },
          body: { ar: "#{who} ألغى حصتك يوم #{f[:old][:ar]} ويقترح #{f[:new][:ar]}#{f[:place]}.#{note(f, :ar)} اقبل أو ارفض من حصصي.",
                  en: "#{who} cancelled your session on #{f[:old][:en]} and suggests #{f[:new][:en]}#{f[:place]}.#{note(f, :en)} Accept or decline in My sessions." } }
      when "accepted"
        { title: { ar: "تم قبول الموعد الجديد", en: "New time accepted" },
          body: { ar: "#{who} قبل موعدك الجديد: #{f[:new][:ar]}#{f[:place]}.", en: "#{who} accepted your new time: #{f[:new][:en]}#{f[:place]}." } }
      when "declined"
        { title: { ar: "تم رفض الموعد الجديد", en: "New time declined" },
          body: { ar: "#{who} لم يستطع #{f[:new][:ar]}. #{still(f, :ar)}", en: "#{who} couldn't do #{f[:new][:en]}. #{still(f, :en)}" } }
      when "withdrawn"
        { title: { ar: "تم سحب الموعد المقترح", en: "Proposed time withdrawn" },
          body: { ar: "#{who} سحب الموعد #{f[:new][:ar]}. تم إلغاء الحصة.", en: "#{who} withdrew #{f[:new][:en]}. The session stays cancelled." } }
      when "expired"
        { title: { ar: "انتهت مهلة الموعد المقترح", en: "Proposed time expired" },
          body: { ar: "لم يتم الرد على الموعد #{f[:new][:ar]}. #{still(f, :ar)}", en: "Nobody answered #{f[:new][:en]}. #{still(f, :en)}" } }
      end
    end
  end
end
