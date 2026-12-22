module ProviderApp
  # Decides what happens to the coming sessions when weekly times change. A session with clients is never taken from them:
  # it stays, at most closed for new bookings.
  class SessionService
    Session = WeeklyTimesDto::Session
    NO_BOOKINGS = WeeklyTimesContext::Bookings.new(any: false, booked: false, held: false)
    WEEKS_AHEAD = 8
    ZONE = ScheduleTime::ZONE
    # `kept_booked`: booked sessions whose weekly time went, stopped or moved. `closed_private`: private times a group stopped.
    # `booked_private`: booked sessions in a group's way.
    Plan = Data.define(:added, :changed, :deleted, :kept_booked, :closed_private, :booked_private)

    def initialize(week) = @week = week

    # Deleting an account (DeleteAccountDto): what happens to the coming sessions of everyone who goes. The place closing: all
    # cancelled, also those with clients. A coach leaving (booked ones stop that deletion first): deleted when never booked; cancelled when a booking still points at it, or when it is a date of a colleague's weekly time, which would
    # otherwise be made again (as AcademyCoaches.remove! does).
    Clear = Data.define(:cancel, :delete)

    def clear_ahead(stopped:)
      return Clear.new(cancel: @week.sessions, delete: []) if @week.owner?

      stopping = stopped.to_set(&:id)
      colleagues = @week.weekly_times.select { _1.published && !stopping.include?(_1.id) }.to_set(&:id)
      cancel, delete = @week.empty_sessions.partition { !_1.untouched? || colleagues.include?(_1.rule_id) }
      Clear.new(cancel: cancel, delete: delete)
    end

    # `steps`: what WeeklyTimeService did, in order. Each is one of the methods below.
    def follow(steps)
      @before = @week.sessions.index_by(&:id)
      @sessions = @before.dup
      @kept_booked = @closed_private = @booked_private = 0
      steps.each { |what, facts| send(what, **facts) }

      Plan.new(added: @sessions.except(*@before.keys).values, deleted: @before.except(*@sessions.keys).values,
               changed: @sessions.values.select { @before.key?(_1.id) && @before[_1.id] != _1 },
               kept_booked: @kept_booked, closed_private: @closed_private, booked_private: @booked_private)
    end

    # A session given to another coach, moved or cancelled, from a SessionChangeDto: its new values, and the coach's empty private times under its
    # hour, which nobody may book any more.
    Given = Data.define(:values, :cancelled)

    def self.give(change, by:, note:)
      Given.new(values: { **coach_values(change, by, note), closed_at: closed_at(change) }, cancelled: change.empty_times)
    end

    # Someone in a session that moves or is cancelled. `why`: nil when they come along, else "package_ends", "busy" or "cancelled". `outcome`: what a booked
    # one got back, from SubscriptionService.
    Person = Data.define(:place, :why, :outcome) do
      def booking = place.booking
      def moved? = why.nil?
      def paying? = booking.status == "pending_payment"
      # They bought this session alone, so leaving it gives the money back, not a session.
      def single? = !place.subscription.nil? && place.subscription.provider_package_id.nil?
    end

    # Who comes along to the new time. In a gym everyone does.
    def self.who_comes(change)
      change.places.map do |place|
        package_ends = place.subscription&.provider_package_id && change.starts_at > place.subscription.ends_at
        why = package_ends ? "package_ends" : ("busy" if place.busy_then)
        Person.new(place: place, why: (why unless change.gym?), outcome: nil)
      end
    end

    # A session moved, with its coach or branch if they change too. It remembers the date it had in its weekly time, so that one
    # isn't made again.
    def self.move(change, people, by:, note:)
      session = change.session
      values = { starts_at: change.starts_at, ends_at: change.ends_at, branch_id: (change.other_branch || session.branch).id, closed_at: closed_at(change),
                 rule_starts_at: session.rule_starts_at || (session.starts_at if session.rule_id),
                 booked_count: [ session.booked_count - people.count { !_1.moved? }, 0 ].max,
                 rescheduled_at: change.now, rescheduled_from: session.starts_at, rescheduled_by: by.id, rescheduled_by_admin: by.is_a?(AdminUser), reschedule_note: note }
      values.merge!(coach_values(change, by, nil)) if change.other_coach
      Given.new(values: values, cancelled: change.empty_times)
    end

    # A session cancelled. Its bookings stay as they are: they say who was in it.
    def self.cancel(change, by:, reason:, leaving:)
      Given.new(values: { status: "cancelled", cancelled_at: change.now, cancel_reason: reason, cancelled_by: by.id, cancelled_by_admin: by.is_a?(AdminUser),
                          cancelled_coach_leaving: leaving }, cancelled: [])
    end

    def self.coach_values(change, by, note)
      { coach_id: (change.new_coach.id unless change.new_coach.is_owner), coach_changed_at: change.now, coach_changed_from_name: change.coach&.name,
        coach_change_note: note, coach_changed_by: by.id, coach_changed_by_admin: by.is_a?(AdminUser) }
    end

    def self.closed_at(change) = (change.session.closed_at unless change.session.reopens?(change.provider))
    private_class_method :coach_values, :closed_at

    private

    # ---- What can happen to a weekly time

    def added(time:) = fill(time)

    def group_changed(time:, other_hour:)
      remake(time)
      follow_sport(time)
      follow_seats(time)
      @kept_booked += booked_of(time).count { !at_hour?(time, _1) } if other_hour
    end

    # By an admin, who can also turn private time into a group and back.
    def edited(time:)
      remake(time)
      follow_sport(time)
      follow_seats(time) if time.group?
    end

    def given_other_type(time:) = remake(time)
    def given_other_sport(time:) = follow_sport(time)

    # Changing who the place is for, once its weekly times are done. A coming session nobody has a seat in, of a type no longer
    # offered, takes the first one offered, in any status (also one only being paid for). A coming open one somebody still holds
    # keeps its type, clients and seats, and takes nobody new. A session with no type is left alone.
    def place_types_changed(audiences:)
      offered = ->(session) { session.audience.nil? || audiences.include?(session.audience) }
      @sessions.values.each { change(_1, audience: audiences.first) if _1.starts_at > @week.now && _1.booked_count.zero? && !offered.(_1) }
      coming.each { change(_1, closed_at: @week.now) if _1.held? && _1.closed_at.nil? && !offered.(_1) }
    end
    def started(time:) = remake(time)

    # `told`: whether the coach hears of its booked sessions here (groups_saved tells them its own way).
    def stopped(time:, told: true)
      @kept_booked += booked_of(time).size if told
      delete_empty(time)
      settle(time)
    end

    # What stays leaves the weekly time, and remembers the date it had in it.
    def deleted(time:)
      @kept_booked += booked_of(time).size
      delete_empty(time)
      settle(time.with(published: false))
      of(time).each { change(_1, rule_id: nil, rule_starts_at: _1.rule_starts_at || _1.starts_at) }
    end

    # An hour of private time never opens over one the coach is booked for, at any branch. Cancelled, not deleted: the date
    # must not come back by itself.
    def week_saved(times:)
      ids = times.to_set(&:id)
      booked = coming.select { @week.of_coach?(_1) && _1.bookings.held }
      coming.select { ids.include?(_1.rule_id) && !_1.bookings.any && overlap_any?(_1, booked) }.each { change(_1, status: "cancelled") }
    end

    # A weekly group can't take an hour its coach is booked for either. Another weekly group's own session doesn't count:
    # groups side by side are the place's choice, and gyms run classes in parallel.
    def groups_saved(groups:, stopped:, times:)
      in_the_way = @week.gym? ? [] : cancel_under_booked(groups, times.index_by(&:id))
      @closed_private += stopped.size
      @booked_private += (in_the_way | stopped.flat_map { booked_of(_1) }.map(&:id)).size
    end

    # ---- What that means for its sessions

    # After a change: empty sessions are made again as the time is now; the others are settled.
    def remake(time)
      delete_empty(time, spare_moved: true)
      settle(time)
      fill(time)
    end

    # Never one with a booking, not even a cancelled one, which still points at it. `spare_moved`: those the owner moved or
    # handed over are where they should be.
    def delete_empty(time, spare_moved: false)
      open_of(time).each { @sessions.delete(_1.id) if _1.untouched? && !(spare_moved && _1.moved?) }
    end

    # What delete_empty left. One that still belongs to the time goes on, and takes bookings again if it was closed; any
    # other is retired. Gyms keep every session as it is.
    def settle(time)
      return if @week.gym?

      open_of(time).each do |session|
        if !time.published || !(session.moved? || on_time?(time, session)) then retire(session)
        elsif !session.moved? && session.booked_count.zero? && !same_session?(time, session) then retire(session)
        elsif session.closed_at && @week.provider.audiences.include?(session.audience) then change(session, closed_at: nil)
        end
      end
    end

    # With clients: takes nobody new. Empty: cancelled, and leaves its time so the date can be offered again.
    def retire(session)
      if session.held? then change(session, closed_at: session.closed_at || @week.now)
      else change(session, status: "cancelled", cancelled_at: @week.now, rule_id: nil)
      end
    end

    # A session on each date of the next weeks that has none. A cancelled one, or one moved away, keeps its date taken.
    def fill(time)
      return unless time.published

      taken = of(time).flat_map { [ _1.starts_at, _1.rule_starts_at ] }.to_set
      coming_starts(time).each { add(time, _1) unless taken.include?(_1) }
    end

    def coming_starts(time)
      today = @week.now.in_time_zone(ZONE).to_date
      (today..(today + (WEEKS_AHEAD * 7))).select { _1.wday == time.weekday }
                                          .map { ZONE.local(_1.year, _1.month, _1.day, time.from / 60, time.from % 60) }.select { _1 >= @week.now }
    end

    # One deleted a moment ago at this very start is taken back instead: one row changed, not two.
    def add(time, starts_at)
      facts = { branch_id: time.branch_id, coach_id: time.coach_id, rule_id: time.id, kind: time.kind, starts_at: starts_at, ends_at: starts_at + time.seconds,
                capacity: time.group? ? time.capacity : 1, audience: time.audience, sport_id: time.sport_id, closed_at: nil }
      back = deleted_at(time, starts_at)
      session = back&.with(**facts) || Session.new(**facts, id: SecureRandom.uuid, rule_starts_at: nil, booked_count: 0, status: "open", cancelled_at: nil,
                                                          rescheduled_at: nil, coach_changed_at: nil, bookings: NO_BOOKINGS, version: nil)
      @sessions[session.id] = session
    end

    def deleted_at(time, starts_at)
      @before_by_start ||= @before.values.reject { _1.moved? || _1.rule_starts_at }.index_by { [ _1.rule_id, _1.starts_at ] }
      @before_by_start[[ time.id, starts_at ]]&.then { _1 unless @sessions.key?(_1.id) }
    end

    # Empty sessions take the time's sport. A booked one keeps what its client chose, and gets it only if it had none.
    # Sessions given to another coach keep theirs.
    def follow_sport(time)
      return if time.sport_id.nil?

      of(time).each { change(_1, sport_id: time.sport_id) if coming?(_1) && _1.coach_id == time.coach_id && (_1.booked_count.zero? || _1.sport_id.nil?) }
    end

    # Sessions with bookings take the group's new seats too, never fewer than are booked. Not those left at an old hour or
    # closed for another type.
    def follow_seats(time)
      return unless time.published

      open_of(time).each do |session|
        next unless session.booked_count.positive? && session.audience == time.audience && (on_time?(time, session) || session.rescheduled_at)

        change(session, capacity: [ time.capacity, session.booked_count ].max)
      end
    end

    # Returns the ids of the booked sessions in the groups' way, without the groups' own.
    def cancel_under_booked(groups, times)
      booked = coming.select { @week.of_coach?(_1) && _1.held? && !weekly_group?(_1, times[_1.rule_id]) }
      return [] if booked.empty?

      empty = groups.flat_map { open_of(_1) }.select { _1.booked_count.zero? && !_1.moved? }
      in_the_way = empty.flat_map do |session|
        over = booked.select { _1.id != session.id && _1.overlaps?(session) }
        change(session, status: "cancelled", cancelled_at: @week.now) if over.any?
        over
      end
      in_the_way.uniq.reject { |session| groups.any? { _1.id == session.rule_id } }.map(&:id)
    end

    def weekly_group?(session, time) = session.kind == "group" && time&.published && session.rescheduled_at.nil? && on_time?(time, session)

    # ---- Reading sessions as they are now

    def of(time) = @sessions.values.select { _1.rule_id == time.id }
    def open_of(time) = of(time).select { coming?(_1) && _1.open? }
    def booked_of(time) = open_of(time).select(&:booked?)
    def coming = @sessions.values.select { coming?(_1) && _1.open? }
    def coming?(session) = session.starts_at >= @week.now
    def overlap_any?(session, others) = others.any? { _1.overlaps?(session) }

    def on_time?(time, session) = local(session).wday == time.weekday && minute(session) == time.from
    def at_hour?(time, session) = minute(session) == time.from
    def minute(session) = local(session).then { (_1.hour * 60) + _1.min }
    def local(session) = session.starts_at.in_time_zone(ZONE)

    def same_session?(time, session)
      session.ends_at - session.starts_at == time.seconds && %i[branch_id coach_id kind audience].all? { session.public_send(_1) == time.public_send(_1) }
    end

    def change(session, **facts) = @sessions[session.id] = session.with(**facts)
  end
end
