module ProviderApp
  # The academy owner gives one open, not-yet-started session to another coach (same time, branch,
  # capacity and bookings). Booked and pending-payment clients get a push + in-app notification, a WhatsApp
  # message, and an email when they have one; the new and the old coach get a push. Everything runs in one transaction.
  # The slot keeps its rule; `coach_changed_at` makes weekly-schedule edits leave it alone.
  # `changed_by` is the provider's GymUser or a CoachNa AdminUser (then `coach_changed_by_admin` is set and
  # the owner also gets an admin push unless they are the new or old coach, who get their usual push).
  # The coach can be from any branch, must teach the session's sport and be free then (CoachCalendar).
  # The owner is a candidate too: their gym user id is posted, and stored as coach_id NULL.
  module SessionCoachChange
    MAX_NOTE = 300

    # Returns { session:, notified:, clients: }, as SessionReschedule does. `slot` must already be this provider's.
    def self.call(provider:, slot:, changed_by:, coach_id:, note: nil)
      note = CoachApp::Input.clean_text(note.to_s).strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      owner = provider.gym_users.find_by(is_owner: true)
      notified = 0
      SessionSlot.transaction do
        target = coaches(provider).find_by(id: coach_id.to_s.presence)
        target_id = target&.is_owner ? nil : target&.id
        planned = slot.starts_at
        target ? CoachCalendar.lock!(provider, target_id, slot, slot.starts_at, slot.ends_at) : slot.lock!
        raise ApiError.new(409, "session already started") if slot.starts_at <= Time.current
        raise ApiError.new(409, "session not open") if slot.status != "open" || slot.starts_at != planned

        old = SessionCoachPush.coach_of(slot, provider)
        new_coach = candidate_scope(provider, slot, old).find_by(id: target&.id) || raise(ApiError.new(400, "invalid coach"))
        CoachCalendar.claim!(provider, target_id, slot, slot.starts_at, slot.ends_at, now: Time.current)

        slot.reopen_if_offered
        slot.update!(coach_id: target_id, coach_changed_at: Time.current,
                     coach_changed_from_name: old&.name, coach_change_note: note, coach_changed_by: changed_by.id,
                     coach_changed_by_admin: changed_by.is_a?(AdminUser))

        clients = Client.where(id: slot.bookings.where(status: %w[booked pending_payment]).select(:client_id)).order(:id).to_a
        booked = slot.bookings.active.order(:created_at).pluck(:client_id, :id).reverse.to_h # each client's first
        clients.each { notify!(_1, slot, provider, new_coach, old, note, booking_id: booked[_1.id]) }
        notified = clients.size
        push_coaches!(slot, new_coach, old, changed_by)
        if changed_by.is_a?(AdminUser)
          ProviderApp::AdminActionPush.call(provider: provider, slot: slot, action: :coach_changed,
                                            already_pushed: [ new_coach.id, old&.id ].compact)
        end
      end

      slot = SessionSlot.includes(:branch, :coach, bookings: %i[client child]).find(slot.id)
      { session: ProviderApp::SessionList.json(slot, owner), notified: notified,
        clients: MoveClients.bookings(slot).map { { id: _1.id, name: Attendee.first_name(_1), moved: true } } }
    end

    def self.coaches(provider) = provider.gym_users.coaching

    # Everyone who coaches here, at any branch, and teaches the slot's sport, minus the current coach. For a booked
    # session, only approved ones.
    def self.candidate_scope(provider, slot, old)
      scope = coaches(provider)
      scope = scope.where("gym_users.sports @> ?::jsonb", [ slot.sport ].to_json) if slot.sport && provider.sports.empty?
      # Somebody is booked: only a coach clients could have chosen themselves.
      if slot.bookings.where(status: %w[booked pending_payment]).exists?
        scope = scope.where("coach_takes_clients(gym_users.provider_id, gym_users.id, CAST(? AS text))", slot.sport)
      end
      old ? scope.where.not(id: old.id) : scope
    end

    # [{ id:, name:, free:, busy:, branchName: }] free first, then those of the session's branch, then by name.
    # `branchName` is set for a coach who doesn't work at the session's branch: where they do (or "").
    def self.candidates(provider:, slot:)
      old = SessionCoachPush.coach_of(slot, provider)
      members = candidate_scope(provider, slot, old).to_a
      at = CoachBranches.active_ids_by_member(members)
      names = provider.branches.pluck(:id, :name).to_h
      list = members.map do |member|
        clash = CoachCalendar.clash(provider, member.is_owner ? nil : member.id, slot.starts_at, slot.ends_at, except: slot)
        own = at[member.id] || []
        { id: member.id, name: member.name, free: clash.nil?,
          branchName: (names[own.first].to_s unless own.include?(slot.branch_id)),
          busy: clash && { startsAt: clash.starts_at.iso8601, branchName: clash.branch.name } }
      end
      list.sort_by { [ list_rank(_1), _1[:name].to_s.downcase, _1[:id] ] }
    end

    def self.list_rank(item) = [ item[:free] ? 0 : 1, item[:branchName].nil? ? 0 : 1 ]

    def self.push_coaches!(slot, new_coach, old, actor)
      SessionCoachPush.call!(new_coach, slot, actor: actor, type: "session_assigned",
                                              title: { ar: "تم إسناد حصة إليك", en: "Session assigned to you" })
      SessionCoachPush.call!(old, slot, actor: actor, type: "session_unassigned",
                                        title: { ar: "تم نقل حصتك لمدرب آخر", en: "Session moved to another coach" },
                                        suffix: { ar: "أصبحت مع #{new_coach.name}", en: "now with #{new_coach.name}" })
    end

    def self.notify!(client, slot, provider, new_coach, old, note, booking_id: nil)
      when_ar = ProviderApp::SessionTimeText.format(slot.starts_at, :ar)
      when_en = ProviderApp::SessionTimeText.format(slot.starts_at, :en)
      group = slot.kind == "group"
      kind_ar = group ? "الجماعية" : "الخاصة"
      kind_en = group ? "group" : "private"
      body_ar = "حصتك #{kind_ar} يوم #{when_ar} في #{slot.branch.name} أصبحت مع #{new_coach.name} بدلًا من #{old&.name}."
      body_en = "Your #{kind_en} session on #{when_en} at #{slot.branch.name} is now with #{new_coach.name} (was #{old&.name})."
      if note
        body_ar += " ملاحظة: #{note}"
        body_en += " Note: #{note}"
      end

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: { ar: "مدرب جديد لحصتك", en: "New coach for your session" },
                   body: { ar: body_ar, en: body_en }, data: { screen: "training_bookings", bookingId: booking_id }.compact },
        type: "session_coach_changed"
      )
      data = { kind: kind_en, whenAr: when_ar, whenEn: when_en, branchName: slot.branch.name, providerName: provider.name,
               newCoachName: new_coach.name, oldCoachName: old&.name.to_s }
      data[:note] = note if note
      ProviderApp::SessionWhatsApp.notify!(client, template: "session_coach_changed", slot: slot, data: data)
      return if client.email.blank?

      payload = { to: client.email, template: "session_coach_changed", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end
  end
end
