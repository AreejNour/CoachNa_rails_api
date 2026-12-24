require "test_helper"
require "support/weekly_times"

# C Task 6 (Rails readers): an undecided session of an open weekly time has no kind or audience yet. The admin's session pages
# say "Open" for it (never "Private"), the coach's calendar treats it as an empty time (as an empty private time today), and
# nobody can be matched to its missing audience.
class Admin::OpenTimesSessionsTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @open = weekly(kind: "group", kinds: %w[private group], audiences: %w[mixed women], at_once: 2, group_size: 6, capacity: 6)
    @undecided = session(@open, kind: nil, audience: nil, capacity: 0, decided_at: nil)
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  test "the admin's session page and its action forms say Open for an undecided session" do
    get "/admin/providers/#{@provider.id}/sessions/#{@undecided.id}"
    assert_response :ok
    assert_includes response.body, "Open (the first booking decides)"
    assert_not_includes response.body, "Private"

    get "/admin/providers/#{@provider.id}/sessions/#{@undecided.id}/cancel"
    assert_response :ok
    assert_includes response.body, "Open (the first booking decides)"
  end

  test "a decided session of the open time says what it was decided as" do
    decided = session(@open, kind: "group", audience: "women", capacity: 6, decided_at: 1.hour.ago, at: 4.days.from_now)
    get "/admin/providers/#{@provider.id}/sessions/#{decided.id}"
    assert_response :ok
    assert_includes response.body, "Group"
    assert_not_includes response.body, "Open (the first booking decides)"
  end

  test "an undecided session keeps its coach free, as an empty private time; nobody matches its missing audience" do
    calendar = ProviderApp::CoachCalendar
    other = session(nil, kind: "private", audience: "mixed", capacity: 1, at: 10.days.from_now)
    assert_includes calendar.slots(@provider, @sara.id, except: other).map(&:id), @undecided.id
    assert_not_includes calendar.taken(@provider, @sara.id, except: other).map(&:id), @undecided.id
    assert_nil calendar.clash(@provider, @sara.id, @undecided.starts_at, @undecided.ends_at, except: other)

    assert_not ProviderApp::SessionAudienceClients.audience_ok?(nil, "female")
    assert_not ProviderApp::SessionAudienceClients.audience_ok?(nil, nil)
  end
end
