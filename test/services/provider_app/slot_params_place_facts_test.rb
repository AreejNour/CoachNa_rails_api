require "test_helper"
require "support/weekly_times"

# D1: a single session says, like a weekly time, whether it is a women-only pool (whole_place) and whether its pool is covered.
class ProviderApp::SlotParamsPlaceFactsTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def parse(**sent)
    params = ActionController::Parameters.new(branchId: @main.id, kind: "group", capacity: 8, startsAt: "2026-12-05T17:00:00+02:00",
                                              endsAt: "2026-12-05T18:00:00+02:00", audience: "mixed", **sent).permit!
    ProviderApp::SlotParams.parse(params, provider: @provider)
  end

  test "a session that doesn't say is neither" do
    assert_equal [ false, false ], parse.values_at(:whole_place, :covered)
  end

  test "a women-only pool, and a covered swimming session" do
    assert_equal [ true, true ], parse(audience: "women", wholePlace: true, covered: true, sport: "swimming").values_at(:whole_place, :covered)
  end

  test "the whole place for anyone but women is a 400" do
    error = assert_raises(ApiError) { parse(audience: "men", wholePlace: true) }
    assert_equal [ 400, ProviderApp::PlaceFacts::WHOLE_PLACE_NOT_WOMEN ], [ error.status, error.message ]
  end

  test "covered on another sport is a 400; a flag that isn't true or false too" do
    error = assert_raises(ApiError) { parse(covered: true, sport: "padel") }
    assert_equal [ 400, ProviderApp::PlaceFacts::COVERED_NOT_SWIMMING ], [ error.status, error.message ]
    error = assert_raises(ApiError) { parse(wholePlace: "yes", audience: "women") }
    assert_equal [ 400, :whole_place ], [ error.status, error.field ]
  end

  test "a single session whose sport isn't sent is covered only when it turns out to be swimming" do
    @provider.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    @sara.sport_ids = [ sport_id("padel") ]
    CoachBranch.find_or_create_by!(gym_user_id: @sara.id, branch_id: @main.id)
    made = ProviderApp::SessionCreate.call(provider: @provider, attrs: parse(coachId: @sara.id, covered: true), created_by: @owner)[:slot]
    assert_equal [ sport_id("padel"), false ], [ made.sport_id, made.reload.covered ]
  end
end
