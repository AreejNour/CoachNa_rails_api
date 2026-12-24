require "test_helper"

# An academy coach (non-owner member) can only read their own schedule; everything else is the owner's.
class ProviderApp::CoachAccessTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012350099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012350001", password_hash: HASH, status: "active")
    @omar = GymUser.create!(provider: @academy, name: "Omar", phone: "+201012350002", password_hash: HASH, status: "active")
    @sara_token = ProviderApp::AccessToken.sign(@sara.id)
  end

  def as_sara = { "Authorization" => "Bearer #{@sara_token}" }
  def data = response.parsed_body["data"]

  def rule_for(coach_id)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: coach_id, kind: "private",
                             weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
  end

  def slot_for(coach_id)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: coach_id, kind: "private",
                        starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
  end

  test "a coach reads their own profile" do
    get "/provider/me", headers: as_sara, as: :json

    assert_response :ok
    assert_equal false, data["user"]["isOwner"]
  end

  test "a coach sees only their own weekly rules" do
    mine = rule_for(@sara.id)
    rule_for(@omar.id)
    rule_for(nil)

    get "/provider/availability", headers: as_sara, as: :json

    assert_response :ok
    assert_equal [ mine.id ], data["rules"].map { _1["id"] }
  end

  test "a coach sees only their own upcoming slots" do
    mine = slot_for(@sara.id)
    slot_for(@omar.id)
    slot_for(nil)

    get "/provider/slots", headers: as_sara, as: :json

    assert_response :ok
    assert_equal [ mine.id ], data["slots"].map { _1["id"] }
  end

  test "a coach sees only their own sessions, whatever coachId they send" do
    mine = slot_for(@sara.id)
    [ mine, slot_for(@omar.id), slot_for(nil) ].each do |slot|
      client = Client.create!(phone: "+2010888#{rand(10_000..99_999)}", password_hash: HASH, full_name: "Nour Ali")
      Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid)
    end

    get "/provider/sessions?coachId=#{@omar.id}", headers: as_sara, as: :json

    assert_response :ok
    assert_equal [ mine.id ], data["sessions"].map { _1["slotId"] }
  end

  test "a coach cannot change anything or read the owner's screens" do
    post "/provider/packages", params: { name: "X", durationDays: 30, pricePiastres: 100 }, headers: as_sara, as: :json
    assert_response :forbidden
    put "/provider/availability/sessions", params: { groups: [ { ruleIds: [], branchId: @branch.id, coachId: nil, weekdays: [ 1 ], startTime: "09:00",
                                                                 endTime: "10:00", audience: "mixed", seats: 6, memberSeats: 0 } ] },
                                           headers: as_sara, as: :json
    assert_response :forbidden
    post "/provider/profile/submit", headers: as_sara, as: :json
    assert_response :forbidden
    %w[/provider/packages /provider/documents /provider/coaches /provider/reviews /provider/profile/status].each do |path|
      get path, headers: as_sara, as: :json
      assert_response :forbidden, path
    end
  end

  test "the owner still sees every rule" do
    rule_for(@sara.id)
    rule_for(nil)

    get "/provider/availability", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }, as: :json
    assert_equal 2, data["rules"].size
  end

  test "a coach gets the academy without its commission or the owner's details" do
    @academy.update!(commission_percent: 20, rejection_reason: "old")
    get "/provider/me", headers: as_sara, as: :json

    # linkUrl: the academy's booking link, which its coaches share too (quick book link M2, owner 2026-12-25).
    assert_equal %w[ageRules audience audiences id kind linkUrl name peopleOfDetermination sports status], data["provider"].keys.sort
    assert_equal "Swim Academy", data["provider"]["name"]
  end

  test "the owner still gets the full provider" do
    get "/provider/me", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }, as: :json
    assert_includes data["provider"].keys, "commissionPercent"
  end

  test "a coach is signed out at once when the academy is suspended" do
    @academy.update!(status: "suspended")
    get "/provider/me", headers: as_sara, as: :json

    assert_response :unauthorized
  end
end
