require "test_helper"
require "support/weekly_times"

# C Task 1 + Task 8 (plan 2026-12-23-c-open-times.md): with only fixed times, the save gives the same answer and the same saved
# rows whether C is on or not. "Before" is the same code with OpenTimes.ready? false (today's path: the old one-choice columns
# only, the availability_rules_mirror trigger fills the new ones); "after" is C on. Fixed cases and random ones, from the same
# data, each undone afterwards. Ids made by the save read "new"; created/updated/decided moments are left out (decided_at is new
# in 0134 and comes from the column default before C).
class ProviderApp::OpenTimesFixedCompareTest < ActiveSupport::TestCase
  include WeeklyTimes

  UUID = /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/
  SKIP_COLUMNS = %w[id created_at updated_at decided_at].freeze

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def saved
    rules = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).to_a }
    sessions = SessionSlot.uncached { SessionSlot.where(provider_id: @provider.id).to_a }
    { rules: rules.map { _1.attributes.except(*SKIP_COLUMNS).merge("id" => _1.id) }, sessions: sessions.map { _1.attributes.except(*SKIP_COLUMNS).merge("id" => _1.id) },
      branches: Branch.uncached { Branch.where(provider_id: @provider.id).pluck(:id, :session_minutes) } }
  end

  def run_save(input_params, c_on:)
    answer = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      work = lambda do
        input = ProviderApp::WeeklyTimesInputValidator.call!(params(**input_params))
        result = ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input)
        times = result.times.map { ProviderApp::AvailabilityRuleJson.call(_1, sport_keys: result.sport_keys).except(:kinds, :audiences, :atOnce, :groupSize) }
        answer = [ *times, { kept_booked: result.kept_booked, closed_private: result.closed_private, booked_private: result.booked_private } ]
      rescue ApiError => e
        answer = [ e.status, e.message ]
      end
      c_on ? work.call : swap_method(ProviderApp::OpenTimes, :ready?, -> { false }) { work.call }
      answer = { answer: answer, **saved }
      raise ActiveRecord::Rollback
    end
    answer
  end

  # Both ways from the same data. Ids that were there before stay; new ones read "new".
  def both(input_params)
    known = Set.new(AvailabilityRule.pluck(:id) + SessionSlot.pluck(:id) + GymUser.pluck(:id) + Branch.pluck(:id) + [ @provider.id ] + Sport.pluck(:id))
    [ false, true ].map do |c_on|
      run_save(input_params, c_on: c_on).transform_values do |part|
        Array(part).map { _1.to_s.gsub(UUID) { |id| known.include?(id) ? id : "new" } }.sort
      end
    end
  end

  def assert_same(input_params, what = input_params.inspect)
    before, after = both(input_params)
    return pass if before == after

    parts = before.keys.reject { before[_1] == after[_1] }.map do |part|
      "#{part}:\n  only before: #{(before[part] - after[part]).first(3).map { _1[0, ENV["FULL"] ? 5000 : 500] }}\n  only now:    #{(after[part] - before[part]).first(3).map { _1[0, ENV["FULL"] ? 5000 : 500] }}"
    end
    flunk "#{what}\n#{parts.join("\n")}"
  end

  def existing!
    @g1 = weekly_with_sessions(weekday: 0, at: "17:00", to: "18:00")
    @g2 = weekly_with_sessions(weekday: 2, at: "10:00", to: "11:00", capacity: 4, member_seats: 2)
    @p1 = weekly_with_sessions(kind: "private", weekday: 1, at: "09:00", to: "10:00", capacity: nil)
    book(coming(@g1).first)
    book(coming(@p1).second)
  end

  test "fixed cases: new, changed, moved, deleted groups and the private week give the same rows" do
    existing!
    assert_same({ groups: [ ask_group([ 0, 3 ], seats: 6) ] }, "a new group on two days")
    assert_same({ groups: [ ask_group([ 0 ], of: [ @g1 ], seats: 12) ] }, "more seats, one booked")
    assert_same({ groups: [ ask_group([ 0 ], at: "18:00", to: "19:00", of: [ @g1 ]) ] }, "another hour, one booked")
    assert_same({ groups: [ ask_group([], of: [ @g1 ]) ] }, "deleted, one booked")
    assert_same({ groups: [ ask_group([ 2, 4 ], at: "10:00", to: "11:00", of: [ @g2 ], seats: 6, memberSeats: 2, audience: "women") ] }, "other days and type")
    assert_same({ week: ask_week({ 1 => %w[09:00 11:00], 3 => %w[15:00 16:00] }) }, "the private week")
    assert_same({ week: ask_week({ 1 => %w[10:00 11:00] }, minutes: 30) }, "the private week, shorter sessions")
    assert_same({ week: ask_week({}), groups: [ ask_group([ 0 ], of: [ @g1 ], seats: 3) ] }, "both at once, fewer seats than booked")
  end

  test "500 random fixed saves give the same rows" do
    existing!
    rng = Random.new(20_261_223)
    500.times do |i|
      groups = Array.new(rng.rand(0..3)) do
        ofs = [ [], [ @g1 ], [ @g2 ] ].sample(random: rng)
        days = (0..6).to_a.sample(rng.rand(ofs.empty? ? 1..3 : 0..3), random: rng)
        hour = rng.rand(7..20)
        seats = rng.rand(1..12)
        ask_group(days, at: format("%02d:00", hour), to: format("%02d:00", hour + 1), of: ofs, seats: seats, memberSeats: rng.rand(0..[ seats, 2 ].min),
                        audience: %w[mixed women men].sample(random: rng))
      end
      groups = groups.uniq { _1[:ruleIds] }.reject { _1[:ruleIds].empty? && _1[:weekdays].empty? }
      week = (ask_week((0..6).to_a.sample(rng.rand(0..3), random: rng).to_h { [ _1, [ format("%02d:00", h = rng.rand(6..18)), format("%02d:00", h + rng.rand(1..3)) ] ] }) if rng.rand < 0.5)
      next if groups.empty? && week.nil?

      assert_same({ week: week, groups: groups }.compact, "random case #{i}")
    end
  end
end
