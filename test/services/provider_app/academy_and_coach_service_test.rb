require "test_helper"
require "support/weekly_times"

class ProviderApp::AcademyAndCoachServiceTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    freeze_time
    make_place
  end

  def allowed(**) = load_week(**).then { |week| assert_no_trips { ProviderApp::AcademyService.new(week).allowed } }
  def taken(without: [], **) = load_week(**).then { |week| assert_no_trips { ProviderApp::CoachService.new(week).hours_taken(without: without) } }

  test "the sports are today's choices: the place's, else the coach's, else the owner's" do
    give_sports(@owner, "tennis")
    give_sports(@sara, "football")
    [ %w[swimming], [] ].each do |own|
      give_sports(@provider, *own)
      # A4: per coach, a time sent with no coach is the owner's own.
      [ @sara, nil, @owner ].each { |coach| assert_equal ProviderApp::SessionSport.choices(@provider, (coach || @owner).id), allowed(coach: coach).sports }
    end
  end

  test "a sport is filled in, kept, asked for or refused" do
    swimming, tennis = sport_id("swimming"), sport_id("tennis")
    one = allowed
    assert_equal [ swimming, swimming ], [ one.sport(nil), one.sport(nil, current: tennis) ]
    give_sports(@sara, "swimming", "tennis")
    two = allowed
    assert_equal [ tennis, tennis ], [ two.sport(tennis), two.sport(nil, current: tennis) ]
    assert_refused(400, "sport required") { two.sport(nil) }
    assert_refused(400, "sport required") { two.kept_sport(nil, current: nil) }
    assert_refused(400, "sport not taught") { two.sport(sport_id("football")) }
    @provider.update!(kind: "gym")
    assert_nil allowed.sport(tennis)
  end

  test "hours taken: published times elsewhere, and groups here" do
    group, there = weekly, weekly(branch: @zayed, kind: "private", weekday: 2, at: "09:00", to: "10:00")
    weekly(kind: "private", weekday: 3)
    weekly(branch: @zayed, weekday: 4, published: false)
    weekly(coach: @omar, weekday: 5)
    assert_equal [ [ 0, 1020, 1080 ], [ 2, 540, 600 ] ], taken.sort
    assert_equal [ [ 2, 540, 600 ] ], taken(without: [ group.id ])
    assert_equal [ [ 0, 1020, 1080 ] ], taken(without: [ there.id ])
  end

  test "the coach's other time at that hour: the earliest, at any branch; touching is fine" do
    time = weekly
    weekly(at: "18:00", to: "19:00")
    weekly(at: "17:00", to: "18:00", weekday: 1)
    weekly(coach: @omar)
    other = -> { load_week.then { |week| ProviderApp::CoachService.new(week).other_time_at(week.times.find { _1.id == time.id }, week.times)&.id } }
    assert_nil other.call
    weekly(at: "17:30", to: "18:30", published: false)
    earliest = weekly(at: "16:30", to: "17:30", branch: @zayed)
    assert_equal earliest.id, other.call
    twin = weekly(at: "16:30", to: "17:15")
    assert_equal [ earliest, twin ].map(&:id).min, other.call # always the same one of two that start together
  end
end
