module ProviderApp
  # Adds one one-off session and tells the right clients (in-app notification + push, through Notify). A private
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
      sport_sent = !attrs[:sport_id].nil?
      attrs[:sport_id] = ProviderApp::SessionSport.for_session(provider, attrs[:coach_id], attrs[:sport_id])
      # D1: covered only on swimming. A sport sent with it was checked by SlotParams (400 unless swimming); only when covered came
      # without a sport is the sport looked up here (one indexed query, in that case only).
      attrs[:covered] = Sport.where(id: attrs[:sport_id], key: ProviderApp::PlaceFacts::SWIMMING).exists? if attrs[:covered] && !sport_sent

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
        notices = [ coach_notice(provider, slot, created_by) ].compact
        if client_id.present?
          booking, left = book!(provider, slot, client_id, now)
          notices << booked_notice(slot, booking, left)
          # A4 review fix 4: the first booking of an academy session with no coach yet asks the owner to choose one.
          notices.concat(ProviderApp::NeedsCoachNotice.first_booking!(slot_ids: [ slot.id ], booking_ids: [ booking.id ], now: now,
                                                                      known_to: (created_by.is_a?(GymUser) ? [ created_by.id ] : nil)))
          booked_client_id = client_id
          booked_name = booking.child&.first_name || booking.client.full_name
          notified = 1
        # Clients only see approved providers and open branches, so nobody is told of a session they can't find. Gyms as before.
        elsif provider.status == "approved" && shown && (provider.kind == "gym" || slot.branch.status == "active")
          told = ProviderApp::SessionAudienceClients.told(provider: provider, kind: slot.kind, audience: slot.audience, now: slot.starts_at, sport: slot.sport_id)
          notices.concat(told.map { new_notice(slot, _1[:client_id]) })
          notified = told.size
        end
        # One insert for all of them, however many clients are told (R24).
        Notify.many!(notices)
      end
      { slot: slot, notified: notified, booked_client_id: booked_client_id, booked_name: booked_name }
    end

    # Tells the slot's coach (the owner when it has none, nobody at an academy: SessionCoachPush) when someone else added the session for them: never the coach adding
    # their own, a removed coach, or a gym's people (SessionCoachPush's rule). The words: Node's session.added.staff.
    def self.coach_notice(provider, slot, created_by)
      return if provider.kind == "gym"

      coach = ProviderApp::SessionCoachPush.coach_of(slot, provider)
      return if coach.nil? || coach.status == "removed" || (created_by.is_a?(GymUser) && coach.id == created_by.id)

      # A2: the gym user who added it already knows (Node forwards nothing to an owner who did it).
      { type: "session.added.staff", channels: %w[in_app push], to: { type: "provider", id: coach.id },
        refs: { slotId: slot.id }, facts: { startsAt: iso(slot.starts_at), coachId: coach.id },
        **(created_by.is_a?(GymUser) ? { known_to: [ created_by.id ] } : {}) }
    end

    def self.iso(time) = time.utc.iso8601(3)

    # Serialises creates for one coach (a NULL coach and the owner are the same person, as in
    # SessionReschedule.coach_slots) so a double submit cannot pass the overlap check twice. At an academy a NULL coach is nobody
    # (A4) and on no calendar: the key is the session's own (`session_id`), or nothing to lock for one not made yet. Also taken by
    # ProviderApp::Replacement, so it is public, and with the same key by SessionChangeWriter (a new time or coach).
    def self.lock_coach!(provider, coach_id, session_id: nil)
      if provider.kind == "academy" && coach_id.nil?
        return unless session_id

        key = "#{provider.id}:session:#{session_id}"
      else
        owner_id = provider.gym_users.find_by(is_owner: true)&.id
        key = "#{provider.id}:#{coach_id || owner_id}"
      end
      SessionSlot.connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{SessionSlot.connection.quote(key)}))")
    end

    # Mirrors Node createBooking. Returns the booking and the person's private sessions left across eligible packages.
    def self.book!(provider, slot, person_id, now)
      client_id, child_id = ProviderApp::SessionAudienceClients.parse_person(person_id)
      client = Client.find_by(id: client_id) || raise(ApiError.new(409, "client cannot be booked"))
      child = child_id && (ClientChild.find_by(id: child_id, client_id: client.id, deleted_at: nil) ||
                           raise(ApiError.new(409, "client cannot be booked")))
      suits = if child
        ProviderApp::SessionAudienceClients.child_may_join?(provider, slot, child) # B: the age rules on the session's date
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
      # C Task 5: a seat must be left (the check createBooking makes in Node; SessionCreate only books the session it just made,
      # so it never fails today, but nothing else guards it).
      raise ApiError.new(409, "session full") unless slot.booked_count < slot.capacity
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

    # Packages with sessions left that are still running at `at`, of the sport id `sport` (nil: any, for a gym).
    def self.eligible(provider, client_id, child_id, at, sport)
      subs = Subscription.joins("JOIN provider_packages pp ON pp.id = subscriptions.provider_package_id")
                  .where(client_id: client_id, child_id: child_id, partner_type: "training", provider_id: provider.id, status: "active")
                  .where("subscriptions.ends_at > ? AND subscriptions.sessions_used < subscriptions.sessions_total", at)
                  .where("pp.booking_type = 'private'")
      sport ? subs.where(sport_id: sport) : subs
    end

    # A new session, to one client it suits. The words: Node's session.new.client; the places are a group's only.
    def self.new_notice(slot, client_id)
      facts = { startsAt: iso(slot.starts_at) }
      facts[:capacity] = slot.capacity if slot.kind == "group"
      { type: "session.new.client", channels: %w[in_app push], to: { type: "client", id: client_id }, refs: { slotId: slot.id }, facts: facts }
    end

    # The client (or their child) was booked straight in. The words: Node's session.booked_by_staff.client.
    def self.booked_notice(slot, booking, left)
      { type: "session.booked_by_staff.client", channels: %w[in_app push], to: { type: "client", id: booking.client_id },
        refs: { bookingId: booking.id }, facts: { startsAt: iso(slot.starts_at), left: left.to_i } }
    end

    private_class_method :coach_notice, :iso, :book!, :busy?, :eligible, :new_notice, :booked_notice
  end
end
