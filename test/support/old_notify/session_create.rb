# TEMPORARY (notification service, Task 12b; remove in Task 15): today's code, copied before the switch to Notify,
# so the old-vs-new comparison (test/notify/session_staff_compare_test.rb) can run the old way.
# Unchanged except the namespace: ProviderApp::OldNotify, so ProviderApp's constants are still found.
module ProviderApp
  module OldNotify
    # Adds one one-off session and tells the right clients (in-app notification + push). A private
    # session can also be booked straight in for one client, drawing from their earliest-ending private
    # package that covers its date, exactly as the client booking in the Node API does (slot lock, then subscription lock).
    # Everything runs in one transaction, so a failure leaves no slot, booking or notification.
    # `created_by` is the provider's GymUser or a CoachNa AdminUser.
    # `client_id` is an id from SessionAudienceClients.private_clients: a client's, or "client:child" for their child.
    # Returns { slot:, notified:, booked_client_id:, booked_name: }.
    module SessionCreate
      # `attrs` is the SlotParams.parse hash (plus audience already normalised by the caller).
      def self.call(provider:, attrs:, created_by:, client_id: nil)
        attrs = attrs.to_h.symbolize_keys
        raise ApiError.new(422, "client only for private sessions") if client_id.present? && attrs[:kind] != "private"

        now = Time.current
        if provider.kind == "gym" # gyms keep their original rule
          raise ApiError.new(400, "session must start in the future") if attrs[:starts_at] <= now
        else
          # Same window as moving a session (SessionReschedule): at least an hour away, at most 30 days ahead.
          raise ApiError.new(400, "session too soon") if attrs[:starts_at] < now + ProviderApp::SessionReschedule::MIN_LEAD
          raise ApiError.new(400, "session too far") if attrs[:starts_at] > now + ProviderApp::SessionReschedule::WINDOW
        end
        ProviderApp::ScheduleRules.require_assigned!(provider, attrs[:coach_id], attrs[:branch_id])
        attrs[:sport_id] = ProviderApp::SessionSport.for_session(provider, attrs[:coach_id], attrs[:sport_id])

        # A coach CoachNa hasn't approved can have sessions, but nobody is put in them or told about them.
        shown = ProviderApp::SportDocumentService.takes_clients?(provider, attrs[:coach_id], attrs[:sport_id])
        raise ApiError.new(409, "coach not approved") if client_id.present? && !shown

        slot = nil
        notified = 0
        booked_client_id = nil
        booked_name = nil
        SessionSlot.transaction do
          candidate = provider.session_slots.new(attrs.merge(rule_id: nil, booked_count: 0, status: "open"))
          # Gym classes run in parallel (a coach-less slot is a class, not a person's time), so no lock or overlap check.
          unless provider.kind == "gym"
            lock_coach!(provider, attrs[:coach_id])
            clash = ProviderApp::SessionReschedule.coach_slots(candidate)
                                                   .where("starts_at < ? AND ends_at > ?", candidate.ends_at, candidate.starts_at)
                                                   .includes(:branch).order(:starts_at).first
            raise ProviderApp::SessionReschedule.busy_error(clash) if clash
          end

          candidate.save!
          slot = candidate
          push_coach!(provider, slot, created_by)
          if client_id.present?
            booking, left = book!(provider, slot, client_id, now)
            push_booked!(provider, slot, booking, left)
            booked_client_id = client_id
            booked_name = booking.child&.first_name || booking.client.full_name
            notified = 1
          # Clients only see approved providers and open branches, so nobody is told of a session they can't find. Gyms as before.
          elsif provider.status == "approved" && shown && (provider.kind == "gym" || slot.branch.status == "active")
            told = ProviderApp::SessionAudienceClients.told(provider: provider, kind: slot.kind, audience: slot.audience, now: slot.starts_at, sport: slot.sport_id)
            told.each { push_open!(provider, slot, _1[:client_id]) }
            notified = told.size
          end
        end
        { slot: slot, notified: notified, booked_client_id: booked_client_id, booked_name: booked_name }
      end

      # Tells the slot's coach when someone else added the session for them (never the coach adding their own).
      def self.push_coach!(provider, slot, created_by)
        return if provider.kind == "gym"

        ProviderApp::SessionCoachPush.for_slot!(
          slot, provider, actor: created_by, type: "session_added",
          title: { ar: "تمت إضافة حصة جديدة لك", en: "New session added for you" }
        )
      end

      # Serialises creates for one coach (a NULL coach and the owner are the same person, as in
      # SessionReschedule.coach_slots) so a double submit cannot pass the overlap check twice. Also taken by
      # ProviderApp::Replacement, so it is public, and with the same key by SessionChangeWriter (a new time or coach).
      def self.lock_coach!(provider, coach_id)
        owner_id = provider.gym_users.find_by(is_owner: true)&.id
        key = "#{provider.id}:#{coach_id || owner_id}"
        SessionSlot.connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{SessionSlot.connection.quote(key)}))")
      end

      # Mirrors Node createBooking. Returns the booking and the person's private sessions left across eligible packages.
      def self.book!(provider, slot, person_id, now)
        client_id, child_id = ProviderApp::SessionAudienceClients.parse_person(person_id)
        client = Client.find_by(id: client_id) || raise(ApiError.new(409, "client cannot be booked"))
        child = child_id && (ClientChild.find_by(id: child_id, client_id: client.id, deleted_at: nil) ||
                             raise(ApiError.new(409, "client cannot be booked")))
        suits = if child
          ProviderApp::SessionAudienceClients.child_ok?(provider, slot.audience, child)
        else
          gender = ClientHealthProfile.where(client_id: client.id).pick(:gender)
          ProviderApp::SessionAudienceClients.audience_ok?(slot.audience, gender)
        end
        raise ApiError.new(409, "client cannot be booked") unless suits

        # One person, one place at a time, at any provider (Node overlap.ts; the client is locked before the slot there too).
        unless provider.kind == "gym"
          client.lock!("FOR NO KEY UPDATE")
          raise ApiError.new(409, "client busy") if busy?(slot, client.id, child&.id)
        end

        slot.lock!
        # A package pays only for a session that starts before it ends.
        subs = eligible(provider, client.id, child&.id, [ now, slot.starts_at ].max, slot.sport_id).order(:ends_at, :id).to_a
        sub = subs.first || raise(ApiError.new(409, "client cannot be booked"))
        sub.lock!
        raise ApiError.new(409, "client cannot be booked") if sub.sessions_used >= sub.sessions_total

        booking = Booking.create!(client_id: client.id, child_id: child&.id, slot_id: slot.id, subscription_id: sub.id,
                                  provider_id: provider.id, party_size: 1, status: "booked", **ProviderApp::CancelRules.copy(provider))
        slot.update!(booked_count: slot.booked_count + 1)
        sub.update!(sessions_used: sub.sessions_used + 1)
        left = eligible(provider, client.id, child&.id, now, slot.sport_id).sum("subscriptions.sessions_total - subscriptions.sessions_used")
        [ booking, left ]
      end

      def self.busy?(slot, client_id, child_id)
        Booking.joins(:slot).where(client_id: client_id, child_id: child_id, status: MoveClients::HOLDING)
               .where.not(slot_id: slot.id).where(session_slots: { status: "open" })
               .where("session_slots.starts_at < ? AND session_slots.ends_at > ?", slot.ends_at, slot.starts_at).exists?
      end

      # Packages with sessions left that are still running at `at`, that go with the sport id `sport` (nil: any).
      def self.eligible(provider, client_id, child_id, at, sport)
        subs = Subscription.joins("JOIN provider_packages pp ON pp.id = subscriptions.provider_package_id")
                    .where(client_id: client_id, child_id: child_id, partner_type: "training", provider_id: provider.id, status: "active")
                    .where("subscriptions.ends_at > ? AND subscriptions.sessions_used < subscriptions.sessions_total", at)
                    .where("pp.booking_type = 'private'")
        sport ? subs.where(sport_id: [ nil, sport ]) : subs
      end

      def self.push_open!(provider, slot, client_id)
        group = slot.kind == "group"
        kind = { ar: group ? "حصة جماعية" : "حصة خاصة", en: group ? "Group session" : "Private session" }
        body = %i[ar en].to_h do |l|
          text = "#{kind[l]} · #{ProviderApp::SessionTimeText.format(slot.starts_at, l)} · #{slot.branch.name}"
          if group
            text += l == :ar ? " · #{places_ar(slot.capacity)}" : " · #{slot.capacity} #{slot.capacity == 1 ? 'place' : 'places'}"
          end
          [ l, text ]
        end
        CoachApp::Outbox.push!(
          payload: { recipient: { type: "client", id: client_id },
                     title: { ar: "حصة جديدة في #{provider.name}", en: "New session at #{provider.name}" }, body: body,
                     data: { screen: "training_slot", providerId: provider.id, branchId: slot.branch_id, slotId: slot.id } },
          type: "training_session_new"
        )
      end

      # Arabic count grammar: مكان واحد, مكانان, ٣-١٠ أماكن, ١١+ مكانًا.
      def self.places_ar(n)
        digits = n.to_s.gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }
        case n
        when 1 then "مكان واحد"
        when 2 then "مكانان"
        when 3..10 then "#{digits} أماكن"
        else "#{digits} مكانًا"
        end
      end

      def self.push_booked!(provider, slot, booking, left)
        coach = ProviderApp::SessionCoachPush.coach_of(slot, provider)
        who = coach&.name.to_s.split.first.presence || provider.name
        left_ar = left.to_s.gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }
        time_ar = ProviderApp::SessionTimeText.format(slot.starts_at, :ar)
        time_en = ProviderApp::SessionTimeText.format(slot.starts_at, :en)
        child = booking.child&.first_name
        CoachApp::Outbox.push!(
          payload: { recipient: { type: "client", id: booking.client_id },
                     title: { ar: child ? "#{who} حجز حصة خاصة لـ#{child}" : "#{who} حجز لك حصة خاصة",
                              en: child ? "#{who} booked #{child} a private session" : "#{who} booked you a private session" },
                     body: { ar: "#{time_ar} · #{slot.branch.name}. تم استخدام حصة من باقتك — متبقٍ #{left_ar}.",
                             en: "#{time_en} · #{slot.branch.name}. 1 session used from your package — #{left} left." },
                     data: { screen: "training_bookings", slotId: slot.id } },
          type: "training_session_booked"
        )
      end

      private_class_method :push_coach!, :book!, :busy?, :eligible, :places_ar, :push_open!, :push_booked!
    end
  end
end
