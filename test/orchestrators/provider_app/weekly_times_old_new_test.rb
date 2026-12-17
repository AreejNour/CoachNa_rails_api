require "test_helper"
require "support/weekly_times_old_route"

# The save in layers gives the same rows and the same answer as the services before it.
class ProviderApp::WeeklyTimesOldNewTest < ActiveSupport::TestCase
  include WeeklyTimesOldRoute

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place(sports: %w[swimming tennis])
  end

  def start(**sent) = old_route(params(**sent), @owner)
  def groups = AvailabilityRule.where(provider: @provider, kind: "group").order(:weekday, :start_time).to_a
  def book_every(nth) = SessionSlot.where(provider: @provider).upcoming.order(:starts_at).each_slice(nth) { book(_1.first) }
  def group(...) = ask_group(...).then { { sport: "swimming", **_1 } }
  def week(days, **) = ask_week(days, sport: "swimming", **)

  def same(label, **sent)
    answer = assert_same_save(label, **sent)
    assert_kind_of Hash, answer, "#{label} was refused: #{answer}"
    answer
  end

  test "adding" do
    same "a group on one day", groups: [ group ]
    same "a group on three days", groups: [ group([ 0, 2, 4 ]) ]
    same "one private day", week: week({ 1 => %w[10:00 13:00] })
    same "twelve private hours", week: week({ 1 => %w[08:00 14:00], 3 => %w[08:00 14:00] }, audience: "kids")
    same "a week with a busy hour, and a group in it", week: week({ 0 => %w[16:00 20:00] }, busy: [ { weekday: 0, start: "19:00" } ]), groups: [ group ]
  end

  test "across both clock changes" do
    [ ZONE.local(2027, 4, 5, 14, 20), ZONE.local(2027, 10, 4, 9, 5) ].each do |moment|
      travel_to moment
      same "#{moment}", week: week({ 5 => %w[00:00 03:00], 4 => %w[22:00 23:00] }), groups: [ group([ 4, 5, 6 ], at: "23:00", to: "23:59") ]
    end
  end

  test "changing a private week with bookings in it" do
    start(week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00], 2 => %w[08:00 13:00] }))
    book_every(4)
    same "the same again", week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00], 2 => %w[08:00 13:00] })
    assert_operator same("half an hour later", week: week({ 0 => %w[08:30 13:30], 1 => %w[08:30 13:30], 2 => %w[08:30 13:30] }))[:keptBooked], :>, 0
    same "shorter sessions", week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00] }, minutes: 30)
    same "another type", week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00], 2 => %w[08:00 13:00] }, audience: "women").tap { |w| w[:days].each { |d| d[:ranges][0][:audience] = "women" } }
    same "another sport", week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00], 2 => %w[08:00 13:00] }).tap { |w| w[:days].each { |d| d[:ranges][0][:sport] = "tennis" } }
    same "an hour busy", week: week({ 0 => %w[08:00 13:00], 1 => %w[08:00 13:00], 2 => %w[08:00 13:00] }, busy: [ { weekday: 0, start: "08:00" }, { weekday: 1, start: "12:00" } ])
    assert_operator same("a group over it", groups: [ group([ 0, 1 ], at: "09:30", to: "11:00") ])[:closedPrivate], :>, 0
    same "all of it deleted", week: week({})
  end

  test "changing a group with bookings in it" do
    start(groups: [ group([ 0, 2, 4 ]) ])
    book_every(3)
    same "only seats", groups: [ group([ 0, 2, 4 ], of: groups, seats: 3) ]
    same "another hour", groups: [ group([ 0, 2, 4 ], of: groups, at: "19:00", to: "20:00") ]
    same "another type and sport", groups: [ group([ 0, 2, 4 ], of: groups, audience: "women", sport: "tennis") ]
    same "other days", groups: [ group([ 1, 2 ], of: groups) ]
    same "given to the owner", groups: [ group([ 0, 2, 4 ], of: groups, coach: @owner) ]
    same "deleted", groups: [ group([], of: groups) ]
    same "turned into private time", week: week({ 0 => %w[17:00 18:00] }), groups: [ group([], of: groups) ]
    AvailabilityRule.where(id: groups.map(&:id)).update_all(published: false)
    same "a stopped one started again", groups: [ group([ 0, 2, 4 ], of: groups) ]
  end

  test "sessions that were closed, moved, handed over, cancelled or left by their client" do
    start(groups: [ group([ 0 ]) ], week: week({ 1 => %w[08:00 10:00] }))
    now = Time.current
    [ "group", "private" ].each do |kind|
      slots = SessionSlot.where(provider: @provider, kind: kind).order(:starts_at).to_a
      slots[0].update!(booked_count: 1, closed_at: now)
      slots[1].update!(closed_at: now)
      slots[2].update!(rule_starts_at: slots[2].starts_at, starts_at: slots[2].starts_at + 2.hours, ends_at: slots[2].ends_at + 2.hours, rescheduled_at: now)
      slots[3].update!(coach: @omar, coach_changed_at: now)
      slots[4].update!(status: "cancelled", cancelled_at: now)
      book(slots[5], "cancelled")
      slots[6].update!(booked_count: 5)
      slots[7].update!(booked_count: 2, audience: "kids", sport: nil)
    end
    same "the same again", groups: [ group([ 0 ], of: groups) ], week: week({ 1 => %w[08:00 10:00] })
    same "fewer seats than are booked", groups: [ group([ 0 ], of: groups, seats: 3) ]
    same "another type", groups: [ group([ 0 ], of: groups, audience: "women") ]
    same "another hour", groups: [ group([ 0 ], of: groups, at: "20:00", to: "21:00") ], week: week({ 1 => %w[08:30 10:30] })
    same "deleted", groups: [ group([], of: groups) ], week: week({})
  end

  # A booked session is in a group's way depending on the other groups at that moment: random cases almost never make these.
  test "two groups at once, the old one with bookings" do
    start(groups: [ group([ 0, 2, 4 ]) ])
    book_every(3)
    old = groups
    moved, fresh = group([ 0, 2, 4 ], of: old, at: "19:00", to: "20:00"), group([ 0, 2, 4 ])
    same "a new one at the old hour, then the old one moves", groups: [ fresh, moved ]
    same "the old one moves, then a new one at its hour", groups: [ moved, fresh ]
    same "the old one moves next to it", groups: [ group([ 0, 2, 4 ], of: old, at: "18:00", to: "19:00"), fresh ]
    same "a new one, and the old one deleted", groups: [ fresh, group([], of: old) ]
  end

  test "refusals" do
    @sara.coach_branches.delete_all
    assert_equal [ 409, "coach not at this branch" ], assert_same_save(week: week({ 0 => %w[08:00 10:00] }))
    assert_equal [ 400, "sport required" ], assert_same_save(groups: [ ask_group(coach: @owner) ])
    @main.update!(status: "hidden")
    assert_equal [ 409, "branch is hidden" ], assert_same_save(groups: [ group(coach: @owner) ])
  end

  # ROUNDS=500 SEED=7 bin/rails test test/orchestrators/provider_app/weekly_times_old_new_test.rb -i /random/
  test "random saves on random weeks" do
    seed = (ENV["SEED"] || rand(100_000)).to_i
    @random = Random.new(seed)
    answers = Array.new((ENV["ROUNDS"] || 30).to_i) do |round|
      answer = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        random_place
        2.times { random_request.then { |sent| unless_refused(ApiError) { start(**sent) } } }
        disturb
        answer = assert_same_save("SEED=#{seed} round #{round} #{@provider.kind}", any_refusal: true, **random_request)
        raise ActiveRecord::Rollback
      end
      answer
    end
    puts "seed #{seed}: #{answers.grep(Hash).size} saved, #{answers.grep(Array).tally}" if ENV["ROUNDS"]
    assert_operator answers.grep(Hash).size, :>, answers.size / 2, "most of the random saves should be saved (seed #{seed})"
  end

  # ---- Random weeks

  def pick(list) = (list[@random.rand(list.size)] if list.any?)
  def one_in(n) = @random.rand(n).zero?
  def clock(minutes) = format("%02d:%02d", minutes / 60, minutes % 60)

  def unless_refused(error, &)
    ActiveRecord::Base.transaction(requires_new: true, &)
  rescue error
    nil
  end

  def random_place
    travel_to pick([ ZONE.local(2026, 12, 1, 12, 0), ZONE.local(2027, 4, 5, 14, 20), ZONE.local(2027, 10, 4, 9, 5) ])
    kind = pick(%w[academy academy trainer gym])
    make_place(kind: kind, sports: kind == "gym" ? [] : pick([ [], %w[swimming], %w[swimming tennis] ]), audiences: pick([ Provider::AUDIENCES, %w[women], %w[mixed kids], Provider::AUDIENCES ]))
    @coach = kind == "academy" ? pick([ @owner, @sara ]) : @owner
    @named = pick([ true, false ]) # the owner, by their id or as nobody
    @coach.update!(sports: pick([ [], %w[tennis], %w[swimming tennis] ]))
    CoachBranch.find_or_create_by!(gym_user_id: @coach.id, branch_id: @zayed.id)
    @main.update!(status: "hidden") if one_in(15)
    CoachBranch.where(gym_user_id: @coach.id, branch_id: @main.id).delete_all if one_in(20)
  end

  def random_request
    branch = one_in(4) ? @zayed : @main
    times = AvailabilityRule.where(provider: @provider, branch: branch, coach_id: @coach == @owner ? [ nil, @owner.id ] : @coach.id).to_a
    week = random_week(branch, times.select { _1.kind == "private" }) if @random.rand(3).positive?
    groups = random_groups(branch, times.select { _1.kind == "group" })
    week ||= random_week(branch, []) if groups.empty?
    { week: week, groups: groups }
  end

  def to_person = @coach == @owner && !@named ? nil : @coach
  def wishes = { audience: pick(@provider.audiences), sport: (pick(ProviderApp::SessionSport.choices(@provider, @coach.id)) unless @provider.kind == "gym" || one_in(12)) }.compact
  def some_days = (0..6).to_a.sample(1 + @random.rand(3), random: @random)

  def random_groups(branch, existing)
    groups = []
    groups << random_group(branch, some_days) if one_in(2)
    if existing.any? && @random.rand(3).positive?
      first = pick(existing)
      same = existing.select { _1.start_time == first.start_time && _1.end_time == first.end_time }.uniq(&:weekday)
      groups << random_group(branch, pick([ same.map(&:weekday), some_days, [] ]), same)
    end
    groups.shuffle(random: @random)
  end

  def random_group(branch, days, of = [])
    from = of.any? && one_in(2) ? (of[0].start_time.hour * 60) + of[0].start_time.min : 15 * (28 + @random.rand(52))
    seats = 1 + @random.rand(14)
    ask_group(days, of: of, coach: to_person, branch: branch, at: clock(from), to: clock(from + pick([ 60, 60, 90, 45 ])), seats: seats, memberSeats: one_in(3) ? @random.rand(seats + 1) : 0, **wishes)
  end

  def random_week(branch, existing)
    minutes = one_in(5) ? pick(Branch::SESSION_MINUTES) : branch.reload.session_minutes
    days = existing.group_by(&:weekday).transform_values { |times| join(times.map { [ (_1.start_time.hour * 60) + _1.start_time.min, (_1.end_time.hour * 60) + _1.end_time.min ] }) }
    @random.rand(3).times { (days[@random.rand(7)] ||= []) << (60 * (8 + @random.rand(12))).then { [ _1, _1 + (minutes * (1 + @random.rand(3))) ] } }
    days.delete(pick(days.keys)) if days.any? && one_in(4)
    days.each_value { |ranges| ranges.map! { |range| range.map { (_1 + 30).clamp(0, 1425) } } if one_in(6) }
    days = days.transform_values { |ranges| join(ranges).first(4) }
    first = days.first
    { **ask_week({}, coach: to_person, branch: branch, minutes: minutes, audience: pick(@provider.audiences)), busy: first && one_in(3) ? [ { weekday: first[0], start: clock(first[1][0][0]) } ] : [],
      days: days.map { |day, ranges| { weekday: day, ranges: ranges.map { |from, to| { start: clock(from), end: clock(to), **(one_in(3) ? {} : wishes) } } } } }
  end

  def join(ranges)
    ranges.sort.each_with_object([]) { |range, joined| joined.any? && joined.last[1] >= range[0] ? joined.last[1] = [ joined.last[1], range[1] ].max : joined << range.dup }
  end

  # What real life does to sessions: booked, paid for, left, cancelled, moved, handed over, closed.
  def disturb
    people = [ nil, @owner.id, @sara.id, @omar.id ]
    now = Time.current
    SessionSlot.where(provider: @provider).order(:starts_at, :id).each do |slot|
      case @random.rand(22)
      when 0 then slot.update_columns(status: "cancelled", cancelled_at: now)
      when 1
        by = pick([ 30, -60, 1440 ]).minutes
        unless_refused(ActiveRecord::RecordNotUnique) { slot.update_columns(rule_starts_at: slot.starts_at, starts_at: slot.starts_at + by, ends_at: slot.ends_at + by, rescheduled_at: now) }
      when 2 then slot.update_columns(coach_id: pick(people), coach_changed_at: now)
      when 3 then slot.update_columns(closed_at: now)
      when 4 then slot.update_columns(sport: pick([ nil, "swimming" ]), audience: pick(%w[mixed women kids]))
      when 5 then slot.update_columns(rule_id: nil, rule_starts_at: slot.starts_at)
      when 6..10
        (slot.kind == "group" ? 1 + @random.rand(3) : 1).times { |i| i.zero? ? book(slot, pick(%w[booked booked pending_payment cancelled])) : slot.increment!(:booked_count) }
      end
    end
    AvailabilityRule.where(provider: @provider).each { _1.update_columns(published: false) if one_in(9) }
  end
end
