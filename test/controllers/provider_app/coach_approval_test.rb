require "test_helper"
require "support/banner_images"

# An academy's coach from being added to being shown to clients: the owner's side, the team's decisions, the messages.
class ProviderApp::CoachApprovalTest < ActionDispatch::IntegrationTest
  include BannerImages

  setup do
    @provider = Provider.create!(kind: "academy", name: "Blue Wave", status: "approved")
    @branch = @provider.branches.create!(name: "Pool", status: "active", governorate: "cairo", area: "maadi")
    @owner = member("Nour Hassan", is_owner: true, coaches: false, email: "nour-#{SecureRandom.hex(4)}@example.com")
    @coach = member("Sara Fathy", sports: %w[swimming])
    @admin = AdminUser.create!(name: "Team", email: "a#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  end

  def member(name, **attrs)
    @provider.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", password_hash: "x", **attrs)
  end

  def add_card(kind, file = upload(png(800, 500), type: "image/png"))
    post "/provider/coaches/#{@coach.id}/cards", params: { kind: kind, file: file }, headers: @auth
  end

  def approval = response.parsed_body.dig("data", "approval")
  def decision = Admin::CoachApprovalDecision
  def card(kind) = @coach.coach_cards.where(kind: kind).order(:created_at).last
  def rule!(coach = @coach) = @provider.availability_rules.create!(branch: @branch, coach: coach, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 8, published: true, sport: coach.sports.first)
  def takes? = ProviderApp::CoachApproval.takes_clients?(@provider, @coach.id, "swimming")
  def pushes = OutboxMessage.where(kind: "push").map { _1.payload["title"]["en"] }
  def emails = OutboxMessage.where(kind: "email").map { _1.payload.slice("to", "template") }

  test "a social link must be a user name or a link to that network" do
    patch "/provider/social-links", params: { instagram: "@bluewave", facebook: "", tiktok: "https://www.tiktok.com/@bluewave" }, headers: @auth, as: :json
    assert_response :success
    [ { instagram: "our page is blue wave" }, { facebook: "https://example.com/bluewave" }, { tiktok: "javascript:alert(1)" } ].each do |links|
      patch "/provider/social-links", params: links, headers: @auth, as: :json
      assert_response :bad_request
      assert_equal "invalid social link", response.parsed_body["error"]
    end
    assert_equal "@bluewave", @provider.reload.social_links["instagram"]
  end

  test "both cards, then the coach: only then do clients get them, and the owner hears once" do
    rule!
    assert_equal [ "package", "coach" ], Admin::ProviderGoLive.missing(@provider)
    get "/provider/coaches", headers: @auth
    sara = response.parsed_body["data"]["coaches"].find { _1["id"] == @coach.id }
    assert_equal [ "waiting", false, %w[missing missing] ], [ sara["approval"]["status"], sara["approval"]["complete"], sara["approval"]["cards"].map { _1["status"] } ]

    add_card("lifeguard")
    assert_response :created
    assert_not approval["complete"]
    add_card("swim_instructor")
    assert approval["complete"]
    assert_equal [ @coach.id ], Admin::CoachApprovalQueue.split.first.map(&:id)

    assert_raises(decision::Error) { decision.approve!(coach: @coach, admin: @admin) }
    %w[lifeguard swim_instructor].each { decision.approve_card!(coach: @coach, card: card(_1), admin: @admin) }
    assert_not takes?
    assert_empty pushes
    decision.approve!(coach: @coach, admin: @admin)
    assert takes?
    assert_equal [ "Sara Fathy is approved" ], pushes
    assert_equal [ { "to" => @owner.email, "template" => "academy_coach_update" } ], emails
    assert_equal [ "package" ], Admin::ProviderGoLive.missing(@provider)
  end

  test "two bad cards are one message with both reasons, and the owner sends the coach again once both are replaced" do
    %w[lifeguard swim_instructor].each { add_card(_1) }
    decision.reject_card!(coach: @coach, card: card("lifeguard"), admin: @admin, reason: "Blurry")
    decision.reject_card!(coach: @coach, card: card("swim_instructor"), admin: @admin, reason: "Expired")
    assert_empty pushes
    decision.reject!(coach: @coach, admin: @admin, reason: decision.suggested_reason(@coach))
    assert_equal [ "Sara Fathy needs a change" ], pushes
    assert_equal "Lifeguard card: Blurry\nSwim instructor card: Expired", @coach.reload.approval_reason

    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :conflict
    add_card("lifeguard")
    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :conflict
    add_card("swim_instructor")
    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :success
    assert_equal "waiting", approval["status"]
    assert_equal 2, @coach.coach_cards.count
  end

  test "a new card waits beside the approved one, which clients keep until it is approved" do
    %w[lifeguard swim_instructor].each { |k| add_card(k); decision.approve_card!(coach: @coach, card: card(k), admin: @admin) }
    decision.approve!(coach: @coach, admin: @admin)
    add_card("lifeguard")
    assert_equal [ "waiting", true ], approval["cards"].first.values_at("status", "hasApproved")
    assert takes?
    decision.reject_card!(coach: @coach, card: @coach.coach_cards.find_by(status: "waiting"), admin: @admin, reason: "Blurry")
    assert takes?
    assert_equal "Sara Fathy: the lifeguard card needs a change", pushes.last
    add_card("lifeguard")
    decision.approve_card!(coach: @coach, card: @coach.coach_cards.find_by(status: "waiting"), admin: @admin)
    assert_equal 2, @coach.coach_cards.count
    assert takes?
  end

  test "only the owner, only their own coach, only a card that is asked for, only a photo" do
    other = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@coach.id)}" }
    post "/provider/coaches/#{@coach.id}/cards", params: { kind: "lifeguard", file: upload(png(800, 500), type: "image/png") }, headers: other
    assert_response :forbidden
    post "/provider/coaches/#{SecureRandom.uuid}/send", headers: @auth
    assert_response :not_found
    add_card("lifeguard", upload("%PDF-1.7 not a photo", type: "application/pdf", name: "a.pdf"))
    assert_response :bad_request
    @coach.update!(sports: %w[tennis])
    add_card("lifeguard")
    assert_response :bad_request
  end

  test "while the academy is reviewed only a rejected coach can be changed" do
    @provider.update!(status: "pending_review")
    patch "/provider/coaches/#{@coach.id}", params: { name: "Sara F" }, headers: @auth, as: :json
    assert_response :conflict
    @coach.update!(approval_status: "rejected", approval_reason: "Full name please")
    patch "/provider/coaches/#{@coach.id}", params: { name: "Sara Fathy Ali" }, headers: @auth, as: :json
    assert_response :success
  end

  test "a coach is never added without man or woman, and it can't be cleared" do
    body = { name: "Omar", phone: "01012345678", country: "EG", sports: %w[tennis], branchIds: [ @branch.id ] }
    post "/provider/coaches", params: body, headers: @auth, as: :json
    assert_response :bad_request
    @coach.update!(gender: "female")
    patch "/provider/coaches/#{@coach.id}", params: { gender: nil }, headers: @auth, as: :json
    assert_response :bad_request
  end

  test "somebody new on a removed coach's number starts again" do
    add_card("lifeguard")
    @coach.update!(status: "removed", sports: [], approval_status: "approved")
    coach = ProviderApp::AcademyCoaches.add!(@provider, name: "New Person", phone: @coach.phone, sports: %w[swimming], details: { gender: "male" })
    assert_equal [ @coach.id, "waiting", 0 ], [ coach.id, coach.approval_status, coach.coach_cards.count ]
  end

  test "a session for a waiting coach is kept, with nobody put in it or told" do
    attrs = { branch_id: @branch.id, coach_id: @coach.id, kind: "private", starts_at: 2.days.from_now.change(min: 0), ends_at: 2.days.from_now.change(min: 0) + 1.hour, capacity: 1, audience: "mixed", sport: "swimming" }
    @coach.coach_branches.create!(branch: @branch)
    error = assert_raises(ApiError) { ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs, created_by: @owner, client_id: SecureRandom.uuid) }
    assert_equal "coach not approved", error.message
    assert_equal 0, ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs, created_by: @owner)[:notified]
  end

  test "social links are saved for the owner and turn into links only on their own sites" do
    patch "/provider/social-links", params: { instagram: " @bluewave.swim ", facebook: "", tiktok: nil }, headers: @auth, as: :json
    assert_response :success
    assert_equal({ "instagram" => "@bluewave.swim", "facebook" => nil, "tiktok" => nil }, response.parsed_body["data"]["provider"]["socialLinks"])
    links = ProviderApp::SocialLinks
    assert_equal "https://www.instagram.com/bluewave.swim", links.url("instagram", "@bluewave.swim")
    assert_equal "https://m.facebook.com/wave?id=1", links.url("facebook", "m.facebook.com/wave?id=1")
    assert_nil links.url("tiktok", "https://evil.example/x")
    assert_nil links.url("instagram", "javascript:alert(1)")
    assert_nil links.url("instagram", "https://evilinstagram.com/x")
  end

  test "a branch keeps what its pool is like, and only known things" do
    patch "/provider/branches/#{@branch.id}", params: { poolFeatures: %w[covered heated], poolNote: " 29 degrees " }, headers: @auth, as: :json
    assert_response :success
    assert_equal [ %w[heated covered], "29 degrees" ], response.parsed_body["data"]["branch"].values_at("poolFeatures", "poolNote")
    patch "/provider/branches/#{@branch.id}", params: { poolFeatures: %w[sharks] }, headers: @auth, as: :json
    assert_response :bad_request
  end

  test "an approved coach's new card is in the team's list again, and the owner hears when the team adds the last one" do
    @coach.update!(sports: %w[tennis swimming], approval_status: "approved")
    assert_empty Admin::CoachApprovalQueue.waiting
    add_card("lifeguard")
    assert_equal [ [ @coach.id ], [] ], Admin::CoachApprovalQueue.split.map { |list| list.map(&:id) }
    decision.approve_card!(coach: @coach, card: card("lifeguard"), admin: @admin)
    assert_empty Admin::CoachApprovalQueue.waiting
    assert_empty pushes
    ProviderApp::CoachApproval.add_card!(@coach, "swim_instructor", upload(png(800, 500), type: "image/png"), by_admin: @admin)
    assert_equal [ "Sara Fathy can now take swimming clients" ], pushes
  end

  test "the owner isn't told clients can book while something else is missing" do
    @coach.update!(sports: %w[tennis])
    rule!
    decision.approve!(coach: @coach, admin: @admin)
    assert_match(/still missing/, OutboxMessage.where(kind: "push").last.payload["body"]["en"])
  end
end
