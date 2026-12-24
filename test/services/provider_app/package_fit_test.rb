require "test_helper"

class ProviderApp::PackageFitTest < ActiveSupport::TestCase
  Fit = ProviderApp::PackageFit

  setup do
    @provider = give_sports(Provider.create!(name: "Fit Coach", kind: "trainer", status: "approved"), "swimming")
    @main = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    @dojo = Branch.create!(provider: @provider, name: "Rehab dojo", status: "active")
  end

  def add_rule(branch, weekday, kind: "group", published: true, start_time: "10:00", end_time: "11:00", audience: "mixed")
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: kind, weekday: weekday, audience: audience,
                             start_time: start_time, end_time: end_time,
                             capacity: (kind == "group" ? 5 : nil), published: published, sport_id: sport_id("swimming"))
  end

  def fit(count: 12, type: "group", days: 30, **rest)
    Fit.call(provider: @provider, session_count: count, booking_type: type, duration_days: days, sport: sport_id("swimming"), **rest)
  end

  test "max_sessions follows the T1 table" do
    assert_equal 0,  Fit.max_sessions([], 30)
    assert_equal 5,  Fit.max_sessions([ 0 ], 30)
    assert_equal 9,  Fit.max_sessions([ 0, 2 ], 30)
    assert_equal 10, Fit.max_sessions([ 0, 1 ], 30)
    assert_equal 13, Fit.max_sessions([ 0, 2, 4 ], 30)
    assert_equal 7,  Fit.max_sessions([ 0 ], 45)
    assert_equal 8,  Fit.max_sessions([ 0 ], 90)
    assert_equal 7,  Fit.max_sessions((0..6).to_a, 7)
  end

  test "partial when it fits at one of two branches" do
    [ 0, 2, 4 ].each { add_rule(@main, _1) }
    [ 0, 2 ].each { add_rule(@dojo, _1) }
    r = fit
    assert_equal :partial, r.status
    assert_equal [ { branchId: @main.id, branchName: "Maadi", maxSessions: 13, maxSessionsLongest: 24, fits: true },
                   { branchId: @dojo.id, branchName: "Rehab dojo", maxSessions: 9, maxSessionsLongest: 16, fits: false } ], r.branches
    assert_empty r.no_times_branches
  end

  test "ok when it fits everywhere" do
    [ 0, 2, 4 ].each { add_rule(@main, _1) }
    assert_equal :ok, fit.status
  end

  test "none when it fits nowhere" do
    [ 0, 2 ].each { add_rule(@dojo, _1) }
    r = fit
    assert_equal :none, r.status
    assert_equal [ 9 ], r.branches.map { _1[:maxSessions] }
  end

  test "no_times when there are no published rules of that type" do
    add_rule(@main, 0, kind: "private")
    r = fit
    assert_equal :no_times, r.status
    assert_empty r.branches
    assert_equal [ { branchId: @main.id, branchName: "Maadi" }, { branchId: @dojo.id, branchName: "Rehab dojo" } ],
                 r.no_times_branches.sort_by { _1[:branchName] }
  end

  test "branches without times of the type are listed apart and never change status" do
    [ 0, 2, 4 ].each { add_rule(@main, _1) }
    r = fit
    assert_equal :ok, r.status
    assert_equal [ { branchId: @dojo.id, branchName: "Rehab dojo" } ], r.no_times_branches
  end

  test "two rules on one weekday count once" do
    add_rule(@main, 0)
    add_rule(@main, 0, start_time: "18:00", end_time: "19:00")
    assert_equal 5, fit.branches.first[:maxSessions]
  end

  test "unpublished rules and rules at an inactive branch are ignored" do
    add_rule(@main, 0, published: false)
    hidden = Branch.create!(provider: @provider, name: "Old", status: "hidden")
    add_rule(hidden, 0)
    r = fit
    assert_equal :no_times, r.status
    assert_empty r.no_times_branches.select { _1[:branchName] == "Old" }
  end

  test "accepts a preloaded context and then queries nothing" do
    add_rule(@main, 0)
    context = Fit.context(@provider)
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
    result = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { fit(context: context) }
    assert_equal :none, result.status
    assert_equal 0, queries
  end

  test "a client can't attend classes meant for another audience" do
    add_rule(@main, 2, audience: "women")
    add_rule(@main, 5, audience: "kids")
    assert_equal 5, fit.branches.first[:maxSessions]
  end

  test "women's and mixed classes add up for women, men's and mixed for men" do
    add_rule(@main, 2, audience: "women")
    add_rule(@main, 5)
    assert_equal 9, fit.branches.first[:maxSessions]
    add_rule(@dojo, 0, audience: "men")
    add_rule(@dojo, 1, audience: "men")
    add_rule(@dojo, 4, audience: "women")
    assert_equal 10, fit.branches.last[:maxSessions]
  end

  test "all mixed is unchanged and a branch of one audience still counts" do
    [ 0, 2 ].each { add_rule(@main, _1) }
    [ 0, 2 ].each { add_rule(@dojo, _1, audience: "kids") }
    assert_equal [ 9, 9 ], fit.branches.map { _1[:maxSessions] }
  end

  test "maxSessionsLongest is the same count over the 8-week horizon" do
    add_rule(@main, 0)
    b = fit(days: 90).branches.first
    assert_equal 8, b[:maxSessions]
    assert_equal 8, b[:maxSessionsLongest]
    assert_equal 5, fit.branches.first[:maxSessions]
    assert_equal 8, fit.branches.first[:maxSessionsLongest]
  end
  test "C: an open time counts for both package kinds and for every client group one of its audiences is for" do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    open = add_rule(@main, 0, audience: "women")
    open.update!(kinds: %w[private group], audiences: %w[women men], group_size: 5)
    add_rule(@main, 2, audience: "men")
    group, private = fit(type: "group"), fit(type: "private")
    # Men: Sunday (open) + Tuesday = 9 in 30 days; private: only the open Sunday (5).
    assert_equal [ 9, 5 ], [ group.branches.first&.dig(:maxSessions), private.branches.first&.dig(:maxSessions) ]
  end

end
