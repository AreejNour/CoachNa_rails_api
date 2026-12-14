module ProviderApp
  # Replacement requests (private-cancel-and-move): after a private session is cancelled, one side may
  # propose a new time. This is the staff side. A client's request (written by the Node API) is accepted
  # or declined by the slot's coach / the owner; a staff proposal (made with the cancel, see
  # SessionCancellation) is withdrawn by staff and answered by the client in the Node API. The rules
  # MIRROR the Node API (src/training/replacement.ts) exactly:
  #  - a request resolves only from `pending`, with its row locked, settlement in the same transaction,
  #    and notifications only when this call changed the status;
  #  - accepting under MIN_LEAD (1 h) before the proposed start, or after it, expires the request instead;
  #  - accepting makes a one-off private slot + booking on the SAME subscription (sessions_used and the
  #    payment untouched); a clash, bad window or time after the package ends is a 409 and the request
  #    stays pending;
  #  - not accepted: client cancel + early -> package gets a session back (no extension; ended -> active)
  #    or a single payment is flagged; client + late -> nothing; staff cancel -> CancelSettlement rules.
  # A request with cancel_kind "move" is about a session that is still booked: accepting moves the booking
  # (to the coach's open slot at that time when there is one, else to a one-off session), anything else
  # changes nothing. It can be accepted until MIN_LEAD before the earlier of the two sessions, and lapses
  # when its session is cancelled or moved.
  # Lock order: request, per-coach advisory lock (SessionCreate.lock_coach!), original slot, subscription.
  module Replacement
    MIN_LEAD = ProviderApp::SessionReschedule::MIN_LEAD
    WINDOW = ProviderApp::SessionReschedule::WINDOW
    MAX_NOTE = ProviderApp::SessionReschedule::MAX_NOTE
    RECENT_DAYS = 7
    # What each action asks for; the requester's side decides who may do it.
    OUTCOME = { "accept" => "accepted", "decline" => "declined", "withdraw" => "withdrawn" }.freeze

    # ---------------------------------------------------------------- list

    # { requests: [...] }: live pending first (soonest proposed time first), then the rest of the last 7 days.
    def self.list(provider:, gym_user:, now: Time.current)
      scope = SessionReplacementRequest.where(provider_id: provider.id)
                                       .where("status = 'pending' OR decided_at >= ?", now - RECENT_DAYS.days)
                                       .includes(:client, booking: %i[slot child])
      rows = scope.to_a.select { visible?(provider, gym_user, _1.booking.slot) }
      subs = Subscription.where(id: rows.map { _1.booking.subscription_id }).index_by(&:id)
      live, rest = rows.partition { live?(_1, now) }
      live = live.sort_by { [ _1.starts_at, _1.id ] }
      rest = rest.sort_by { [ -(_1.decided_at || _1.starts_at).to_f, _1.id ] }
      { requests: (live + rest).map { json(_1, subs[_1.booking.subscription_id], now, gym_user) } }
    end

    def self.json(req, sub, now, gym_user)
      live = live?(req, now)
      lapsed = req.status == "pending" && !live
      {
        id: req.id, kind: req.move? ? "move" : "cancelled", answerBy: answer_by(req).iso8601, status: lapsed ? "expired" : req.status, clientName: req.client.full_name, clientId: req.client_id,
        childName: req.booking.child&.first_name,
        oldStartsAt: req.booking.slot.starts_at.iso8601, startsAt: req.starts_at.iso8601, endsAt: req.ends_at.iso8601,
        note: req.note, requestedBy: req.requested_by_type,
        mine: req.requested_by_type == "staff" && req.requested_by_id == gym_user.id,
        canAnswer: live && req.requested_by_type == "client", canWithdraw: live && req.requested_by_type == "staff" && (gym_user.is_owner || req.requested_by_id == gym_user.id),
        link: link(sub)
      }
    end

    def self.link(sub)
      return { kind: "single", left: nil, total: nil } if sub.nil? || sub.provider_package_id.nil?

      { kind: "package", left: [ sub.sessions_total.to_i - sub.sessions_used.to_i, 0 ].max, total: sub.sessions_total.to_i }
    end

    # Pending and still answerable; anything else reads as expired.
    def self.live?(req, now)
      req.status == "pending" && now <= answer_by(req) && standing?(req)
    end

    # The last moment it can be accepted: MIN_LEAD before the proposed start; for a move also before the
    # session it would replace, so the client knows which one to go to.
    def self.answer_by(req)
      (req.move? ? [ req.starts_at, req.booking.slot.starts_at ].min : req.starts_at) - MIN_LEAD
    end

    # False for a move whose session is no longer on (cancelled by anyone); true for every other request.
    def self.standing?(req)
      !req.move? || (req.booking.status == "booked" && req.booking.slot.status == "open")
    end

    # The slot's coach, the owner when the slot has no coach, and the owner always.
    def self.visible?(provider, gym_user, slot)
      return true if gym_user.is_owner
      return false if provider.kind == "gym"

      slot.coach_id == gym_user.id
    end

    # ---------------------------------------------------------------- answer (controller entry)

    # action: "accept" | "decline" | "withdraw". Returns { status:, slot: } (slot only for accept).
    def self.answer(provider:, gym_user:, id:, action:, now: Time.current)
      outcome = OUTCOME.fetch(action)
      result = nil
      SessionReplacementRequest.transaction do
        req = SessionReplacementRequest.lock.find_by(id: id, provider_id: provider.id) || raise(ApiError.new(404, "not found"))
        raise ApiError.new(404, "not found") unless visible?(provider, gym_user, req.booking.slot)

        asking_client = req.requested_by_type == "client"
        raise ApiError.new(403, "not allowed") if outcome == "withdrawn" ? asking_client : !asking_client
        # Only whoever proposed (or the provider owner) takes a staff proposal back.
        raise ApiError.new(403, "not allowed") if outcome == "withdrawn" && !gym_user.is_owner && req.requested_by_id != gym_user.id

        result = resolve!(req, outcome, actor: { type: "staff", id: gym_user.id }, now: now)
      end

      # Compared after the commit: an expiry settles and notifies even though the answer is a 409.
      if result[:status] != outcome
        raise ApiError.new(409, result[:status] == "expired" ? "expired" : "not pending")
      end

      out = { status: result[:status] }
      out[:slot] = new_slot_json(provider, result[:new_booking_id]) if outcome == "accepted"
      out
    end

    def self.new_slot_json(provider, booking_id)
      slot = SessionSlot.includes(:branch, :coach, bookings: %i[client child]).find(Booking.find(booking_id).slot_id)
      ProviderApp::SessionList.json(slot, provider.gym_users.find_by(is_owner: true))
    end

    # ---------------------------------------------------------------- resolve

    # Settles one request exactly once. `req` is re-read FOR UPDATE here (callers inside `answer` already hold
    # the lock; the re-lock is free). Not pending: returns its status with changed: false and nothing runs.
    # Returns { status:, new_booking_id:, changed: }. Raises ApiError(409) from an accept that cannot be
    # honoured (the surrounding transaction rolls back and the request stays pending).
    def self.resolve!(req, outcome, actor:, now: Time.current)
      result = nil
      SessionReplacementRequest.transaction do
        req = SessionReplacementRequest.lock.find(req.id)
        if req.status != "pending"
          result = { status: req.status, new_booking_id: req.new_booking_id, changed: false }
          next
        end

        # Too late to accept (started, or under an hour away): it lapses (and settles) instead.
        final = outcome == "accepted" && !live?(req, now) ? "expired" : outcome
        gone = !standing?(req) # a move whose session went away ends without a word: that change was told already
        new_booking_id = nil
        outcome_info = nil # what a staff cancel's settlement gave back, told to the client
        if final == "accepted"
          new_booking_id = (req.move? ? move_session!(req, now) : create_session!(req, now)).id
        elsif req.move?
          # Nothing was cancelled, so there is nothing to give back.
        elsif req.cancel_kind == "client"
          settle_client_cancel!(req.booking, req.early, now)
        else
          outcome_info = ProviderApp::CancelSettlement.settle(req.booking, now)
        end

        req.update!(status: final, new_booking_id: new_booking_id, decided_at: now, decided_by_type: actor&.dig(:type),
                    decided_by_id: actor&.dig(:id))
        ProviderApp::ReplacementNotify.call(final, req, settlement: outcome_info) unless gone
        result = { status: final, new_booking_id: new_booking_id, changed: true }
      end
      result
    end

    # Client cancel that was not replaced. Late: nothing. Early: a package gets its session back (never
    # below 0, NO end-date extension, `ended` -> `active`); a single session's payment is flagged.
    def self.settle_client_cancel!(booking, early, now)
      return unless early

      sub = Subscription.lock.find_by(id: booking.subscription_id)
      return unless sub

      if sub.provider_package_id
        sub.sessions_used = [ sub.sessions_used.to_i - 1, 0 ].max
        sub.status = "active" if sub.status == "ended" && ProviderApp::CancelSettlement.reactivatable?(sub)
        sub.save!
      else
        ProviderApp::CancelSettlement.flag_refund(sub, now)
      end
    end

    # ---------------------------------------------------------------- the replacement session

    # A cancelled, failed or still-unpaid subscription cannot take a new session.
    def self.inactive_status?(status)
      %w[cancelled payment_failed checkout_open].include?(status) || status.to_s.start_with?("pending")
    end

    # The coach said yes to a move: the client leaves the old session (its slot opens again) and takes the
    # coach's open slot at the new time, or a one-off session when that slot is gone and the coach is free.
    # sessions_used and the payment are untouched.
    def self.move_session!(req, now)
      booking = req.booking
      orig = SessionSlot.find(booking.slot_id)
      ProviderApp::SessionCreate.lock_coach!(orig.provider, orig.coach_id)
      orig.lock!
      booking.lock!
      raise ApiError.new(409, "not pending") unless booking.status == "booked" && orig.status == "open" && orig.starts_at > now

      check_time!(req, booking, now)
      booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: now)
      orig.update!(booked_count: [ orig.booked_count - 1, 0 ].max)

      target = ProviderApp::SessionReschedule.coach_slots(orig)
                                             .where(kind: "private", starts_at: req.starts_at, ends_at: req.ends_at)
                                             .where("booked_count < capacity").where(orig.sport ? { sport: [ nil, orig.sport ] } : {})
                                             .order(:id).lock.first
      return create_session!(req, now) unless target

      target.update!(booked_count: target.booked_count + 1)
      book!(req, target)
    end

    # The proposed time is in the window, inside the package, and the subscription can take a session.
    def self.check_time!(req, booking, now)
      lead = req.starts_at - now
      raise ApiError.new(409, "invalid time") if lead < MIN_LEAD || lead > WINDOW

      sub = Subscription.find_by(id: booking.subscription_id)
      raise ApiError.new(409, "subscription not active") if sub && inactive_status?(sub.status)
      raise ApiError.new(409, "after package ends") if sub&.provider_package_id && req.starts_at > sub.ends_at
    end

    def self.book!(req, slot)
      Booking.create!(client_id: req.client_id, child_id: req.booking.child_id, slot: slot, subscription_id: req.booking.subscription_id,
                      provider_id: req.provider_id, party_size: 1, status: "booked")
    end

    # The session is being cancelled or moved by staff, who tell the client themselves: their open request to
    # move it ends. `lock_moves!` goes before the slot's lock (the order accepting uses), `close_moves!` after.
    def self.lock_moves!(slot) = open_moves(slot).lock.pluck(:id)

    def self.close_moves!(slot, actor:, now:)
      open_moves(slot).update_all(status: "declined", decided_at: now, decided_by_type: "staff",
                                  decided_by_id: (actor.id if actor.is_a?(GymUser)))
    end

    def self.open_moves(slot)
      SessionReplacementRequest.pending.moves.where(booking_id: Booking.where(slot_id: slot.id).select(:id))
    end
    private_class_method :open_moves

    # Makes the one-off private slot + booking on the cancelled booking's subscription. Takes the same
    # per-coach advisory lock as SessionCreate.lock_coach!, then the original slot's row lock, then rechecks
    # the window, the package end and the coach clash (SessionReschedule.coach_slots scoping). The cancelled
    # session's own slot is a clash only while open with someone booked; open and empty it is closed here
    # when it overlaps the new time.
    def self.create_session!(req, now)
      booking = req.booking
      orig = SessionSlot.find(booking.slot_id)
      ProviderApp::SessionCreate.lock_coach!(orig.provider, orig.coach_id)
      orig.lock!

      check_time!(req, booking, now)

      overlap = "starts_at < ? AND ends_at > ?"
      clash = ProviderApp::SessionReschedule.coach_slots(orig).where(overlap, req.ends_at, req.starts_at).includes(:branch).order(:starts_at).first
      if clash.nil? && orig.status == "open" && orig.booked_count.positive? && orig.starts_at < req.ends_at && orig.ends_at > req.starts_at
        clash = orig
      end
      raise ProviderApp::SessionReschedule.busy_error(clash) if clash

      if orig.status == "open" && orig.booked_count.zero? && orig.starts_at < req.ends_at && orig.ends_at > req.starts_at
        orig.update!(status: "cancelled", cancelled_at: now)
      end

      slot = SessionSlot.create!(provider_id: req.provider_id, branch_id: orig.branch_id, coach_id: orig.coach_id, rule_id: nil,
                                 kind: "private", starts_at: req.starts_at, ends_at: req.ends_at, capacity: 1, booked_count: 1,
                                 status: "open", audience: orig.audience, sport: orig.sport)
      book!(req, slot)
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "coach busy")
    end

    # ---------------------------------------------------------------- the staff proposal (made with a cancel)

    # Validates a proposal given with a staff cancel and returns { starts_at:, note: }. 400 on a bad time or
    # note (same window as moving a session).
    def self.parse_proposal(raw, now: Time.current)
      raise ApiError.new(400, "invalid proposal") unless raw.respond_to?(:to_unsafe_h) || raw.is_a?(Hash)

      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      raw = raw.with_indifferent_access
      starts_at = ProviderApp::SessionReschedule.parse_time(raw[:startsAt] || raw[:starts_at])
      raise ApiError.new(400, "invalid time") if starts_at < now + MIN_LEAD || starts_at > now + WINDOW

      note = raw[:note].to_s.strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      { starts_at: starts_at, note: note }
    end

    # Inside SessionCancellation's transaction (slot locked): records the cancel on the booking and opens the
    # pending request (cancel_kind staff, early). Settlement waits for the request's outcome.
    def self.propose!(slot:, booking:, proposal:, gym_user:, now:)
      sub = Subscription.find_by(id: booking.subscription_id)
      if sub&.provider_package_id && proposal[:starts_at] > sub.ends_at
        raise ApiError.new(400, "after package ends")
      end

      ends_at = proposal[:starts_at] + (slot.ends_at - slot.starts_at)
      clash = ProviderApp::SessionReschedule.coach_slots(slot).where("starts_at < ? AND ends_at > ?", ends_at, proposal[:starts_at])
                                            .includes(:branch).order(:starts_at).first
      raise ProviderApp::SessionReschedule.busy_error(clash) if clash

      booking.update!(status: "cancelled", cancelled_by: "staff", cancelled_at: now)
      SessionReplacementRequest.create!(
        booking_id: booking.id, provider_id: slot.provider_id, client_id: booking.client_id, requested_by_type: "staff",
        requested_by_id: gym_user.id, starts_at: proposal[:starts_at], ends_at: ends_at, note: proposal[:note], status: "pending",
        early: true, cancel_kind: "staff"
      )
    end
  end
end
