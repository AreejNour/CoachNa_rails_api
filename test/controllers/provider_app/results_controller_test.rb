require "test_helper"

# The owner's figures: sessions held, the people in them, who came, and each coach's.
class ProviderApp::ResultsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @main = Branch.create!(provider: @academy, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    @owner = member("Owner", "+201012365099", is_owner: true)
    @sara = member("Sara", "+201012365001")
    @omar = member("Omar", "+201012365002", status: "removed")
    @mona = client("Mona Ali", 1)
    @nour = client("Nour Samy", 2)
  end

  def member(name, phone, **more) = GymUser.create!({ provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active" }.merge(more))
  def client(name, n) = Client.create!(phone: format("+2010995%05d", n), password_hash: HASH, full_name: name)
  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def data = response.parsed_body["data"]

  # A session that has started was marked finished (at its start, so the counts are those of the start-time rule before it).
  # The owner's own carry the owner's id (A4).
  def held(at, *clients, coach: @owner, branch: @main, attendance: nil, **more)
    finished = at <= Time.current ? { finished_at: at, finished_by: "coach" } : {}
    slot = SessionSlot.create!({ sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach&.id, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 10, **finished }.merge(more))
    clients.each { |c| Booking.create!(client: c, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked", attendance: attendance) }
    slot
  end

  def review(rating, coach: @sara, from: @mona, **more)
    TrainingReview.create!({ client: from, provider: @academy, coach_id: coach.id, rating: rating, status: "visible" }.merge(more))
  end

  def results(query = {}, path: "", as_user: @owner) = get("/provider/results#{path}", params: query, headers: auth(as_user))

  test "sessions that started with a client, different people, and each coach" do
    held(2.days.ago, @mona, @nour, coach: @sara)
    held(3.days.ago, @mona)
    held(4.days.ago, @nour, coach: @omar)
    held(1.day.from_now, @mona) # still ahead
    held(2.days.ago) # nobody
    held(2.days.ago, @mona, status: "cancelled")
    review(5)

    results

    assert_response :ok
    assert_equal [ 3, 2 ], data.values_at("sessions", "clients")
    assert_equal [ [ "Owner", 1, nil, false ], [ "Sara", 1, 5.0, false ], [ "Omar", 1, nil, true ] ],
                 data["coaches"].map { _1.values_at("name", "sessions", "rating", "removed") }.sort_by { |n, *| %w[Owner Sara Omar].index(n) }
    assert_equal({ "averageRating" => 5.0, "reviewCount" => 1 }, data["rating"].slice("averageRating", "reviewCount"))
  end

  test "a child and their parent are two people" do
    child = ClientChild.create!(client_id: @mona.id, first_name: "Adam", date_of_birth: "2016-01-01", gender: "male")
    slot = held(2.days.ago, @mona)
    Booking.create!(client: @mona, child: child, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked")
    results
    assert_equal 2, data["clients"]
  end

  test "a coach with nothing in the period is listed with zero, one who left isn't" do
    held(60.days.ago, @mona, coach: @sara)
    held(60.days.ago, @mona, coach: @omar)
    results({ from: 10.days.ago.iso8601 })
    assert_equal [ [ "Owner", 0 ], [ "Sara", 0 ] ], data["coaches"].map { _1.values_at("name", "sessions") }.sort
    assert_equal 0, data["sessions"]
  end

  test "by branch and dates; the rating is for all time, the number clients see" do
    held(2.days.ago, @mona, branch: @zayed)
    held(20.days.ago, @mona)
    review(4, created_at: 100.days.ago)
    results({ branchId: @zayed.id })
    assert_equal 1, data["sessions"]
    results({ from: 10.days.ago.iso8601, to: Time.current.iso8601 })
    assert_equal 1, data["sessions"]
    assert_equal 4.0, data.dig("rating", "averageRating")
  end

  test "one coach: who came, sessions a day, stars" do
    held(Time.utc(2026, 11, 2, 21, 30), @mona, @nour, coach: @sara, attendance: "attended") # 11:30 pm in Cairo
    held(Time.utc(2026, 11, 2, 22, 30), @mona, coach: @sara, attendance: "missed") # half past midnight, the next day
    held(Time.utc(2026, 11, 5, 15), @mona, coach: @sara)
    review(5)
    review(4, from: @nour)
    review(1, from: @nour, coach: @sara, status: "hidden")
    travel_to Time.utc(2026, 11, 20) do
      results(path: "/coaches/#{@sara.id}")
    end
    assert_response :ok
    assert_equal [ 3, 2 ], data.values_at("sessions", "clients")
    assert_equal({ "attended" => 2, "missed" => 1, "unmarked" => 1 }, data["attendance"])
    assert_equal({ "2026-11-02" => 1, "2026-11-03" => 1, "2026-11-05" => 1 }, data["days"])
    assert_equal [ 4.5, 2 ], data["rating"].values_at("averageRating", "reviewCount")
    assert_equal({ "5" => 1, "4" => 1, "3" => 0, "2" => 0, "1" => 0 }, data.dig("rating", "stars"))
    assert_equal "Sara", data.dig("coach", "name")
  end

  # A4: at an academy a session with no coach is nobody's yet (the academy will choose), not the owner's.
  test "the owner's own are those with the owner's id, not sessions with no coach" do
    held(2.days.ago, @mona, coach: nil)
    held(3.days.ago, @mona, coach: @owner)
    results(path: "/coaches/#{@owner.id}")
    assert_equal 1, data["sessions"]
  end

  # A4: a review that names nobody belongs to the academy, not to the owner.
  test "the owner's rating is the reviews that name them, not reviews that name nobody" do
    review(5, coach: @owner)
    TrainingReview.create!(client: @nour, provider: @academy, rating: 2, status: "visible")
    results
    assert_equal [ 5.0, 1 ], data["coaches"].find { _1["isOwner"] }.values_at("rating", "reviewCount")
    results(path: "/coaches/#{@owner.id}")
    assert_equal [ 5.0, 1 ], data["rating"].values_at("averageRating", "reviewCount")
  end

  test "a private coach's reviews carry no coach" do
    trainer = give_sports(Provider.create!(name: "Youssef", kind: "trainer", status: "approved"), "tennis")
    me = GymUser.create!(provider: trainer, name: "Youssef", phone: "+201012365050", password_hash: HASH, status: "active", is_owner: true)
    TrainingReview.create!(client: @mona, provider: trainer, rating: 3, status: "visible")
    results(path: "/coaches/#{me.id}", as_user: me)
    assert_equal [ 3.0, 1 ], data["rating"].values_at("averageRating", "reviewCount")
  end

  test "the owner only, and only their own coaches" do
    results(as_user: @sara)
    assert_response :forbidden
    other = give_sports(Provider.create!(name: "Other", kind: "trainer", status: "approved"), "tennis")
    boss = GymUser.create!(provider: other, name: "Boss", phone: "+201012365051", password_hash: HASH, status: "active", is_owner: true)
    results(path: "/coaches/#{@sara.id}", as_user: boss)
    assert_response :not_found
    results({ from: "x" })
    assert_response :bad_request
  end
end
