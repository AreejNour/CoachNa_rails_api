module ProviderApp
  # A coach's "yes" to a client's request for another time, decided from what ReplacementContext read: no query. The same rules
  # as Replacement#resolve!, create_session!, move_session! and check_time!, in the same order; the client is told as
  # ReplacementNotify tells them.
  class ReplacementService
    MIN_LEAD = Replacement::MIN_LEAD
    WINDOW = Replacement::WINDOW

    # What to save. `orig`: the asked-about session's new values ({} when it stays). `booking`: the old booking's (a move).
    # `target`: the coach's session the client joins (a move), else nil. `new_session`/`new_booking`: rows to add.
    # `extend_to`: a single session's purchase now ends then. `clash_check`: whether the save looks again for a clash.
    # `orig_session`, `old_booking`, `owner_id`: as read, for the save's versions and its calendar lock.
    Plan = Data.define(:request, :orig_session, :old_booking, :owner_id, :orig, :booking, :target, :new_session, :new_booking, :extend_to, :subscription,
                      :notice, :clash_check, :now)

    def initialize(loaded, now:, by:) = (@l, @now, @by = loaded, now, by)

    # Pending and still answerable. Anything else (already answered, too late) goes the old way, which settles and tells.
    def acceptable_now? = request["status"] == "pending" && @now <= answer_by && standing?

    def accept
      move? ? move : create(orig_count: session["booked_count"])
    end

    private

    def request = @l.request
    def session = @l.session
    def booking = @l.booking
    def move? = request["cancel_kind"] == "move"
    def time(value) = value.is_a?(String) ? Time.zone.parse(value) : value # JSON rows hold text, plain rows times
    def starts_at = time(request["starts_at"])
    def ends_at = time(request["ends_at"])

    def answer_by = (move? ? [ starts_at, time(session["starts_at"]) ].min : starts_at) - MIN_LEAD
    def standing? = !move? || (booking["status"] == "booked" && session["status"] == "open")

    # The coach said yes to a move: the client leaves the old session and takes the coach's open slot at the new time, or a
    # one-off session when there is none.
    def move
      raise ApiError.new(409, "not pending") unless booking["status"] == "booked" && session["status"] == "open" && time(session["starts_at"]) > @now

      check_time!
      left = [ session["booked_count"] - 1, 0 ].max
      cancelled = { status: "cancelled", cancelled_by: "client", cancelled_at: @now }
      target = @l.targets.first
      return create(orig_count: left, booking: cancelled) unless target

      plan(orig: { booked_count: left }, booking: cancelled, target: target, slot_id: target["id"], slot_ends_at: time(target["ends_at"]),
           branch_name: target["branch_name"], clash_check: false)
    end

    # A one-off private session on the same subscription. The asked-about session is a clash only while somebody is booked in it;
    # open and empty over the new time, it is cancelled.
    def create(orig_count:, booking: {})
      check_time! unless move? && booking.any? && @checked
      over_orig = session["status"] == "open" && time(session["starts_at"]) < ends_at && time(session["ends_at"]) > starts_at
      clash = @l.calendar.first
      clash ||= { "starts_at" => session["starts_at"], "branch_name" => @l.branch_name } if over_orig && orig_count.positive?
      raise ApiError.new(409, "coach busy", conflict: { startsAt: time(clash["starts_at"]).in_time_zone.iso8601, branchName: clash["branch_name"] }) if clash

      orig = move? ? { booked_count: orig_count } : {}
      orig = orig.merge(status: "cancelled", cancelled_at: @now) if over_orig && orig_count.zero?
      id = SecureRandom.uuid
      new_session = { id: id, provider_id: request["provider_id"], branch_id: session["branch_id"], coach_id: session["coach_id"], rule_id: nil, kind: "private",
                      starts_at: starts_at, ends_at: ends_at, capacity: 1, booked_count: 1, status: "open", audience: session["audience"],
                      sport_id: session["sport_id"], created_at: @now, updated_at: @now }
      plan(orig: orig, booking: booking, target: nil, slot_id: id, slot_ends_at: ends_at, branch_name: @l.branch_name, new_session: new_session, clash_check: true)
    end

    # In this order: the coach can still take clients, the time is in the window, the purchase can take a session and it is
    # still on then.
    def check_time!
      @checked = true
      raise ApiError.new(409, "coach not approved") unless @l.takes_clients

      lead = starts_at - @now
      raise ApiError.new(409, "invalid time") if lead < MIN_LEAD || lead > WINDOW

      sub = @l.subscription
      raise ApiError.new(409, "subscription not active") if sub && Replacement.inactive_status?(sub["status"])
      raise ApiError.new(409, "after package ends") if sub && sub["provider_package_id"] && starts_at > time(sub["ends_at"])
    end

    def plan(orig:, booking:, target:, slot_id:, slot_ends_at:, branch_name:, clash_check:, new_session: nil)
      new_booking = { id: SecureRandom.uuid, client_id: request["client_id"], child_id: self.booking["child_id"], slot_id: slot_id,
                      subscription_id: self.booking["subscription_id"], provider_id: request["provider_id"], party_size: 1, status: "booked", created_at: @now,
                      **CancelRules::COLUMNS.values.to_h { [ _1, self.booking[_1.to_s] ] } } # as CancelRules.copy, from the read row
      Plan.new(request: request, orig_session: session, old_booking: self.booking, owner_id: @l.owner_id, orig: orig, booking: booking, target: target, new_session: new_session, new_booking: new_booking,
               extend_to: (slot_ends_at if single?), subscription: @l.subscription, notice: notice(branch_name), clash_check: clash_check, now: @now)
    end

    # A session bought alone: its purchase now ends with the new session.
    def single? = @l.subscription && @l.subscription["partner_type"] == "training" && @l.subscription["provider_package_id"].nil?

    # The client hears it, with the branch of the session they now go to.
    def notice(branch_name)
      handler = session["coach_id"] ? @l.coach&.fetch(:name) : @l.owner_name
      facts = { who: handler.to_s.split.first.presence || @l.provider[:name], first: @l.client[:name].to_s.split.first.to_s,
                place: branch_name ? " · #{branch_name}" : "", move: move?, old: ReplacementNotify.times(time(session["starts_at"])),
                new: ReplacementNotify.times(starts_at) }
      { recipient: { type: "client", id: request["client_id"] }, **ReplacementNotify.to_client("accepted", facts), data: { screen: "training_bookings" } }
    end
  end
end
