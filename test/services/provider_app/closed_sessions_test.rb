require "test_helper"
require "support/give_session"

# `closed_at`: a session that keeps its clients but takes no new ones (its weekly time, its coach or its type
# is gone). The same sessions with nobody in them are cancelled instead.
class ProviderApp::ClosedSessionsTest < ActiveSupport::TestCase
  include ChangesSessions

  ZONE = ProviderApp::ScheduleTime::ZONE

  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @seq = 0
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @other = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    @owner = member("Omar", is_owner: true)
    @sara = member("Sara")
    @lina = member("Lina")
    @client = Client.create!(phone: phone, password_hash: "h", full_name: "Nour Ali")
  end

  teardown { CoachApp::QueuePublisher.adapter = nil }

  def phone = format("+2010777%05d", @seq += 1)

  def member(name, **attrs)
    give_sports(GymUser.create!({ provider: @academy, name: name, phone: phone, status: "active", coaches: true }.merge(attrs)), "swimming").tap do |user|
      [ @branch, @other ].each { |b| user.coach_branches.create!(branch_id: b.id) }
    end
  end

  def attrs(**over)
    { branch_id: @branch.id, coach_id: @sara.id, kind: "group", weekday: 1, start_time: "18:00", end_time: "19:00", capacity: 10,
      audience: "mixed", sport: "swimming", published: true }.merge(over)
  end

  # The admin's form for these attrs.
  def form(attrs)
    { branch_id: attrs[:branch_id], coach_id: attrs[:coach_id].to_s, kind: attrs[:kind], weekday: attrs[:weekday].to_s, start_time: attrs[:start_time],
      end_time: attrs[:end_time], capacity: attrs[:capacity].to_s, audience: attrs[:audience], sport: attrs[:sport], note: "", published: attrs[:published] ? "1" : "0" }.compact
  end

  # One weekly time changed by an admin: the only way to add, edit, publish, unpublish or remove one by itself.
  def admin(action, time = nil, **over)
    input = Admin::WeeklyTimeInputValidator.call!(form(attrs(**over)), academy: @academy.kind == "academy") if %i[create update].include?(action)
    Admin::ChangeWeeklyTimeOrchestrator.call(provider: Provider.find(@academy.id), action: action, time: time && AvailabilityRule.find(time.id), input: input)
  end

  def rule(**over) = AvailabilityRule.find(admin(:create, **over).time.id)

  # The coach app's save: Sara's private week at the main branch, and groups.
  def save_week(days, busy: [], audience: nil)
    week = { branchId: @branch.id, coachId: @sara.id, sessionMinutes: 60, audience: "mixed", busy: busy,
             days: days.map { |weekday, (from, to)| { weekday: weekday, ranges: [ { start: from, end: to, audience: audience }.compact ] } } }
    coach_save(week: week)
  end

  def coach_save(week: nil, groups: [])
    input = ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(week: week, groups: groups).permit!)
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@academy.id), user: @owner, input: input)
  end

  def group_body(of: [], weekdays: [ 1 ], **over)
    a = attrs(**over)
    { ruleIds: of.map(&:id), branchId: a[:branch_id], coachId: a[:coach_id], weekdays: weekdays, startTime: a[:start_time], endTime: a[:end_time],
      audience: a[:audience], sport: a[:sport], seats: a[:capacity], memberSeats: 0 }
  end
  def nth(rule, index) = rule.session_slots.order(:starts_at).offset(index).first

  def book(slot, status: "booked", **over)
    slot.update!(booked_count: slot.booked_count + 1) unless status == "cancelled"
    sub = Subscription.create!(client: @client, partner_type: "training", provider_id: @academy.id, status: "active", price_piastres: 1,
                               commission_percent: 10, commission_piastres: 0, starts_at: Time.current, ends_at: 90.days.from_now, sessions_total: 8, sessions_used: 1)
    Booking.create!({ client: @client, slot: slot, provider: @academy, subscription_id: sub.id, party_size: 1, status: status }.merge(over))
  end

  # The first three sessions of the rule: booked, being paid for, and one its only client left.
  def used(rule)
    list = [ nth(rule, 0), nth(rule, 1), nth(rule, 2) ]
    book(list[0])
    book(list[1], status: "pending_payment", hold_expires_at: 10.minutes.from_now)
    book(list[2], status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
    list
  end

  def assert_closed(slot)
    slot.reload
    assert_equal "open", slot.status
    assert_not_nil slot.closed_at, "takes no new bookings"
  end

  def assert_settled(booked, held, left)
    [ booked, held ].each do |slot|
      assert_closed(slot)
      assert_equal 1, slot.booked_count
    end
    assert_equal "cancelled", left.reload.status
  end

  test "deleting a weekly time closes its booked and held sessions and cancels the empty one it kept" do
    group = rule
    slots = used(group)
    seats = slots.first.capacity
    admin(:destroy, group)
    assert_settled(*slots)
    assert_equal seats, slots.first.reload.capacity
  end

  test "unpublishing closes them, publishing again opens them and makes the empty one anew" do
    group = rule
    booked, held, left = used(group)
    admin(:unpublish, group)
    assert_settled(booked, held, left)

    admin(:publish, group)
    assert_nil booked.reload.closed_at
    assert_nil held.reload.closed_at
    again = group.session_slots.open.where(starts_at: left.starts_at)
    assert_equal [ [ 0, nil ] ], again.pluck(:booked_count, :closed_at)
  end

  test "a new time closes what is left at the old one; going back opens it" do
    group = rule
    booked, held, left = used(group)
    admin(:update, group, start_time: "20:00", end_time: "21:00")
    assert_settled(booked, held, left)
    assert group.session_slots.open.where(closed_at: nil).any?

    admin(:update, group)
    assert_nil booked.reload.closed_at
  end

  test "new seats leave the booked session open" do
    group = rule
    booked, = used(group)
    admin(:update, group, capacity: 12)
    assert_equal [ nil, 12 ], [ booked.reload.closed_at, booked.capacity ]
  end

  test "saving the week without a time closes its sessions" do
    private_time = rule(kind: "private", capacity: nil)
    slots = used(private_time)
    save_week({ 2 => %w[10:00 11:00] })
    assert_settled(*slots)
  end

  test "marking a weekly time busy closes it, freeing it opens it again" do
    private_time = rule(kind: "private", capacity: nil)
    booked, held, left = used(private_time)
    save_week({ 1 => %w[18:00 19:00] }, busy: [ { weekday: 1, start: "18:00" } ])
    assert_settled(booked, held, left)
    save_week({ 1 => %w[18:00 19:00] })
    assert_nil booked.reload.closed_at
  end

  test "a removed group day and a re-timed group close theirs" do
    monday = rule
    tuesday = rule(weekday: 2)
    gone = used(tuesday)
    moved = used(monday)
    coach_save(groups: [ group_body(of: [ monday, tuesday ], start_time: "20:00", end_time: "21:00") ])
    assert_settled(*gone)
    assert_settled(*moved)
  end

  test "removing a coach leaves nothing of theirs on sale" do
    _, _, left = used(rule)
    Booking.where(status: %w[booked pending_payment]).update_all(status: "cancelled")
    single = one_off
    book(single, status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
    ProviderApp::AcademyCoaches.remove!(@academy, @sara)
    assert_equal "cancelled", left.reload.status
    assert_equal "cancelled", single.reload.status
    assert_equal 0, @academy.session_slots.upcoming.open.where(coach_id: @sara.id, closed_at: nil, booked_count: 0).count
  end

  test "hiding a branch closes its sessions" do
    group = rule
    slots = used(group)
    ProviderApp::SlotGenerator.stop!(@academy.availability_rules.where(branch_id: @branch.id))
    assert_settled(*slots)
    assert_not group.reload.published
  end

  def one_off(**over)
    at = 6.days.from_now.change(usec: 0)
    SessionSlot.create!({ provider: @academy, branch: @branch, coach_id: @sara.id, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 6,
                          booked_count: 0, status: "open", audience: "mixed", sport_id: sport_id("swimming") }.merge(over))
  end

  test "a type no longer offered closes the booked session without touching its seats" do
    group = rule
    booked, held, left = used(group)
    single = one_off
    book(single)
    ProviderApp::ProviderAudience.set!(@academy, %w[women])
    assert_settled(booked, held, left)
    assert_closed(single)
    assert_equal [ "mixed", 10, 1 ], [ booked.audience, booked.capacity, booked.booked_count ]
    # The hour itself is still offered, to women.
    assert_equal [ "women" ], group.session_slots.open.where(starts_at: left.starts_at).pluck(:audience)

    admin(:unpublish, group)
    admin(:publish, group)
    assert_closed(booked)
  end

  test "moving or giving a closed session opens it only when it is offered and its time is on" do
    group = rule
    booked, held, = used(group)
    admin(:destroy, group)
    to = 10.days.from_now.change(usec: 0)
    # The weekly time was deleted: its free seats don't go back on sale with a move.
    move_session(@academy, booked.reload, by: @owner, at: to.iso8601)
    assert_closed(booked)
    give_session(@academy, held.reload, by: @owner, to: @lina)
    assert_closed(held)

    single = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: booked.branch, coach_id: held.coach_id, kind: "private", starts_at: to + 2.days,
                                 ends_at: to + 2.days + 1.hour, capacity: 1, status: "open", audience: booked.audience, closed_at: Time.current)
    move_session(@academy, single, by: @owner, at: (to + 3.days).iso8601)
    assert_nil single.reload.closed_at

    paused = rule(weekday: 3)
    kept, given, = used(paused)
    admin(:unpublish, paused)
    give_session(@academy, kept.reload, by: @owner, to: @lina)
    assert_closed(kept)

    given.update!(rule_id: nil)
    ProviderApp::ProviderAudience.set!(@academy, %w[women])
    give_session(@academy, given.reload, by: @owner, to: @lina)
    assert_closed(given)
  end

  test "a closed session whose client left doesn't keep the coach's hour" do
    group = rule(kind: "private", capacity: nil)
    booked, = used(group)
    admin(:destroy, group)
    booked.update!(booked_count: 0)
    Booking.where(slot_id: booked.id).update_all(status: "cancelled")
    at = booked.reload.starts_at
    assert at < 30.days.from_now
    travel_to(at - 2.days) do
      result = ProviderApp::SessionCreate.call(provider: @academy, created_by: @owner, attrs: {
        branch_id: @branch.id, coach_id: @sara.id, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 1, audience: "mixed", sport_id: sport_id("swimming") })
      assert_equal "open", result[:slot].status
    end
  end

  test "gyms keep today's sessions exactly" do
    @academy.update!(kind: "gym")
    group = rule(sport: nil)
    booked, held, left = used(group)
    admin(:destroy, group)
    [ booked, held, left ].each { assert_equal [ "open", nil ], _1.reload.then { |s| [ s.status, s.closed_at ] } }
  end

  # ---- a weekly group over the coach's booked sessions

  def next_monday(hour) = ZONE.now.next_occurring(:monday).change(hour: hour)

  def single_at(at, **over) = one_off(starts_at: at, ends_at: at + 1.hour, kind: "private", capacity: 1, **over)

  # The coach app's save of one new group; the owner saves it.
  def save_group(**over) = coach_save(groups: [ group_body(**over) ])

  test "a new group leaves out the hours the coach is booked or being paid for, and counts them" do
    book(a = single_at(next_monday(18)))
    book(b = single_at(next_monday(18) + 7.days, branch: @other), status: "pending_payment", hold_expires_at: 10.minutes.from_now)
    result = save_group
    assert_equal 2, result.booked_private
    on = AvailabilityRule.find(result.times.sole.id).session_slots.open.pluck(:starts_at)
    assert on.any?
    [ a, b ].each { assert_not_includes on, _1.starts_at }
  end

  # A4: at an academy the owner's own sessions carry the owner's id; one with no coach is nobody's, so in nobody's way.
  test "the owner's own sessions carry the owner's id; one with no coach is in nobody's way" do
    book(single_at(next_monday(18), coach_id: nil))
    assert_equal 0, save_group(coach_id: @owner.id).booked_private
    book(single_at(next_monday(20), coach_id: @owner.id))
    assert_equal 1, save_group(coach_id: nil, start_time: "20:00", end_time: "21:00").booked_private
  end

  test "another coach's session, an empty one and a cancelled one don't stop a group" do
    book(single_at(next_monday(18), coach_id: @lina.id))
    single_at(next_monday(18))
    book(single_at(next_monday(18), status: "cancelled"))
    result = save_group
    assert_equal 0, result.booked_private
    assert_equal 0, AvailabilityRule.find(result.times.sole.id).session_slots.where(status: "cancelled").count
  end

  test "weekly groups side by side keep working" do
    first = rule(coach_id: nil)
    book(nth(first, 0))
    # One start per time (sets plan, owner 2026-12-24): the second group starts half an hour later, still side by side.
    result = save_group(coach_id: nil, start_time: "18:30", end_time: "19:30")
    assert_equal 0, result.booked_private
    assert_equal 0, AvailabilityRule.find(result.times.find { _1.id != first.id }.id).session_slots.where(status: "cancelled").count
  end

  test "one weekly group saved on its own gives way too" do
    book(slot = single_at(next_monday(18)))
    assert_not_includes rule.session_slots.open.pluck(:starts_at), slot.starts_at
  end

  # ---- beside the Node API's hourly job, which adds the sessions a published weekly time lacks

  # The statements that matter for order: the weekly time locked, and sessions deleted.
  def order_of(&)
    seen = []
    note = lambda do |*, payload|
      seen << :rule_locked if payload[:sql].match?(/FROM "availability_rules".*FOR UPDATE/m)
      seen << :sessions_deleted if payload[:sql].match?(/\ADELETE FROM "session_slots"/)
      seen << :branch_locked if payload[:sql].match?(/FROM "branches".*FOR UPDATE/m)
    end
    ActiveSupport::Notifications.subscribed(note, "sql.active_record", &)
    seen.chunk_while { _1 == _2 }.map(&:first)
  end

  # Saving weekly times locks only the sessions it changes (WeeklyTimesWriter); the hourly job beside it is tested in
  # weekly_times_races_test.rb and weekly_time_races_test.rb. Changing the place's types saves the same way since 2026-12-22: a
  # session the job adds meanwhile is seen at the save, which reads again (approved E3, docs/superpowers/plans/2026-12-22-step-14-part-3.md).
  test "changing the place's types reads again when the hourly job adds a session meanwhile, and leaves none of the old type" do
    time = rule
    load = ProviderApp::PlaceAudienceContext.method(:load)
    reads = 0
    job = lambda do |**asked|
      load.call(**asked).tap do
        next unless (reads += 1) == 1

        later = nth(time, 0).starts_at + 10.weeks # a date the job could add, past what we make
        SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: time.coach_id, rule_id: time.id, kind: time.kind, starts_at: later,
                            ends_at: later + 1.hour, capacity: time.capacity, booked_count: 0, status: "open", audience: time.audience)
      end
    end
    swap_method(ProviderApp::PlaceAudienceContext, :load, job) { ProviderApp::ProviderAudience.set!(@academy, %w[kids]) }
    assert_equal 2, reads
    assert_empty time.session_slots.upcoming.open.where(booked_count: 0).where.not(audience: "kids")
  end

  test "removing a coach cancels, not deletes, the date of another coach's weekly time they were given" do
    theirs = rule(coach_id: @lina.id)
    given = nth(theirs, 1)
    given.update!(coach_id: @sara.id, coach_changed_at: Time.current)
    ProviderApp::AcademyCoaches.remove!(@academy, @sara)
    assert_equal [ "cancelled", theirs.id ], [ given.reload.status, given.rule_id ]
  end
end
