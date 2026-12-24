require "test_helper"
require "support/give_session"
require "support/admin_weekly_time_change"

# The sport of weekly times, sessions and packages at an academy whose coaches set their own sports:
# Hana teaches swimming, Omar football, Sara both swimming and yoga.
class ProviderApp::SessionSportTest < ActionDispatch::IntegrationTest
  include ChangesSessions
  include AdminWeeklyTimeChange

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Sports Academy", kind: "academy", status: "approved")
    give_sports(@provider, :swimming, :football, :yoga, :tennis, :padel)
    @branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @seq = 0
    @owner = member("Owner", [], is_owner: true, coaches: false)
    @hana = member("Hana", %w[swimming])
    @omar = member("Omar", %w[football])
    @sara = member("Sara", %w[swimming yoga])
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def member(name, sports, **o)
    @seq += 1
    m = give_sports(GymUser.create!(provider: @provider, name: name, phone: format("+2010665%05d", @seq), password_hash: HASH,
                        status: "active", coaches: true, **o), *sports)
    m.coach_branches.create!(branch_id: @branch.id)
    m
  end

  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]

  def call(verb, path, params = nil)
    send(verb, "/provider#{path}", params: params, headers: { "Authorization" => "Bearer #{@token}" }, as: :json)
  end

  # The coach app's save: a private week, or groups.
  def save(week: nil, groups: []) = call(:put, "/availability/sessions", { week: week, groups: groups })

  def week_body(coach, ranges, **o)
    { branchId: @branch.id, coachId: coach.id, sessionMinutes: 60, audience: "mixed", days: [ { weekday: 2, ranges: ranges } ] }.merge(o)
  end

  def package_body(**o)
    { name: "Four", sessionCount: 4, bookingType: "group", durationDays: 30, pricePiastres: 50_000 }.merge(o)
  end

  def group_rule(coach, sport, weekday: 1)
    AvailabilityRule.create!(provider: @provider, branch_id: @branch.id, coach_id: coach.id, kind: "group", weekday: weekday, start_time: "18:00", end_time: "19:00",
                             capacity: 6, published: true, audience: "mixed", sport_id: sport && sport_id(sport)).tap { ProviderApp::SlotGenerator.materialize_rule(_1) }
  end

  def package(kind, sport)
    ProviderPackage.create!(provider: @provider, name: "#{sport} #{kind}", duration_days: 30, price_piastres: 80_000,
                            session_count: 8, booking_type: kind, party_size: kind == "private" ? 1 : nil, sport_id: sport && sport_id(sport))
  end

  def subscriber(kind, sport, name: "Client", **o)
    @seq += 1
    c = Client.create!(phone: format("+2010666%05d", @seq), password_hash: HASH, full_name: "#{name} #{@seq}")
    Subscription.create!({ client: c, coach: nil, partner_type: "training", provider_id: @provider.id, provider_package_id: package(kind, sport).id,
                           status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000, sport_id: sport && sport_id(sport),
                           starts_at: 1.day.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: 0 }.merge(o))
    c
  end

  def book!(slot)
    c = Client.create!(phone: format("+2010667%05d", @seq += 1), password_hash: HASH, full_name: "Booked")
    Booking.create!(client: c, slot: slot, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    slot.update!(booked_count: 1)
    slot
  end

  # ---------------------------------------------------------------- weekly times

  test "a coach with one sport is never asked, and the sessions get it" do
    save(week: week_body(@hana, [ { start: "18:00", end: "19:00" } ]))
    assert_response :ok
    assert_equal [ "swimming" ], data["rules"].map { _1["sport"] }
    assert_equal [ "swimming" ], AvailabilityRule.find(data["rules"].sole["id"]).session_slots.includes(:sport).map(&:sport_key).uniq
  end

  test "a coach with several has to choose, and only what they teach" do
    hour = ->(**o) { week_body(@sara, [ { start: "18:00", end: "19:00", **o } ]) }
    save(week: hour.())
    assert_equal [ 400, "sport required" ], [ response.status, error ]
    save(week: hour.(sport: "football"))
    assert_equal [ 400, "sport not taught" ], [ response.status, error ]
    save(week: hour.(sport: "chess"))
    assert_equal [ 400, "validation failed" ], [ response.status, error ]
    save(week: hour.(sport: "yoga"))
    assert_equal [ "yoga" ], data["rules"].map { _1["sport"] }
  end

  test "an admin's edit that doesn't say keeps the sport; another coach's sport takes over" do
    rule = group_rule(@sara, "yoga")
    assert_equal sport_id("yoga"), admin_change(@provider, :update, rule, capacity: "8", sport: nil).time.sport_id
    assert_equal sport_id("football"), admin_change(@provider, :update, rule, coach_id: @omar.id, sport: nil).time.sport_id
  end

  test "a booked session keeps the sport it has" do
    rule = group_rule(@sara, "yoga")
    booked = book!(rule.session_slots.order(:starts_at).first)
    admin_change(@provider, :update, rule, sport: "swimming")
    assert_equal "yoga", booked.reload.sport_key
    admin_change(@provider, :update, rule, sport: "yoga")
    assert_equal "yoga", booked.reload.sport_key
    assert_equal [ "yoga" ], rule.session_slots.where(booked_count: 0).includes(:sport).map(&:sport_key).uniq
  end

  test "each range of the week has its own sport, and changing one keeps its booked session" do
    ranges = ->(second) { [ { start: "09:00", end: "11:00", sport: "swimming" }, { start: "17:00", end: "18:00", sport: second } ] }
    save(week: week_body(@sara, [ { start: "09:00", end: "11:00" } ]))
    assert_equal [ 400, "sport required" ], [ response.status, error ]
    save(week: week_body(@sara, ranges.("yoga")))
    assert_equal %w[swimming swimming yoga], data["rules"].map { _1["sport"] }
    evening = @provider.availability_rules.find_by(start_time: "17:00")
    booked = book!(evening.session_slots.order(:starts_at).first)
    save(week: week_body(@sara, ranges.("swimming")))
    assert_equal "swimming", evening.reload.sport_key
    assert_equal "yoga", booked.reload.sport_key
    save(week: week_body(@sara, [ { start: "09:00", end: "11:00" }, { start: "17:00", end: "18:00" } ]))
    assert_response :ok, "an older app doesn't say, so each time keeps its sport"
    assert_equal %w[swimming swimming swimming], data["rules"].map { _1["sport"] }
  end

  test "every weekly time saved ends with a sport: a new hour without one is refused, kept hours keep theirs" do
    save(week: week_body(@sara, [ { start: "09:00", end: "11:00", sport: "yoga" } ]))
    save(week: week_body(@sara, [ { start: "09:00", end: "11:00" }, { start: "17:00", end: "18:00" } ]))
    assert_equal [ 400, "sport required" ], [ response.status, error ]
    save(week: week_body(@sara, [ { start: "09:00", end: "11:00" }, { start: "17:00", end: "18:00", sport: "swimming" } ]))
    assert_equal %w[yoga yoga swimming], data["rules"].map { _1["sport"] }
    assert_equal 0, @provider.availability_rules.where(sport_id: nil).count + @provider.session_slots.where(sport_id: nil).count
  end

  test "someone with no sport can't be given weekly times or sessions" do
    @owner.update!(coaches: true)
    error = assert_raises(ApiError) { ProviderApp::SessionSport.for_session(@provider, @owner.id, nil) }
    assert_equal [ 400, "sport required" ], [ error.status, error.message ]
  end

  test "a weekly group has one sport on all its days" do
    body = { branchId: @branch.id, coachId: @sara.id, ruleIds: [], weekdays: [ 1, 3 ], startTime: "18:00", endTime: "19:00", seats: 8, audience: "mixed" }
    save(groups: [ body.merge(sport: "yoga") ])
    assert_response :ok
    assert_equal %w[yoga yoga], data["rules"].map { _1["sport"] }
    save(groups: [ body.merge(ruleIds: data["rules"].map { _1["id"] }, weekdays: [ 1, 3, 5 ]) ])
    assert_equal %w[yoga yoga yoga], data["rules"].map { _1["sport"] }
  end

  # ---------------------------------------------------------------- one-off sessions

  def slot_body(coach, **o)
    start = 3.days.from_now.change(hour: 14)
    { branchId: @branch.id, coachId: coach.id, kind: "group", startsAt: start.iso8601, endsAt: (start + 1.hour).iso8601, capacity: 6, audience: "mixed" }.merge(o)
  end

  test "a session on one date asks too, and tells only clients whose package is of its sport" do
    swimmer = subscriber("group", "swimming")
    subscriber("group", "football")
    older = subscriber("group", "football", sport_id: nil)
    call(:post, "/slots", slot_body(@sara))
    assert_equal [ 400, "sport required" ], [ response.status, error ]
    OutboxMessage.delete_all
    call(:get, "/slots/preview?kind=group&coachId=#{@hana.id}")
    assert_equal 1, data["total"], "a package with no sport goes with none"
    call(:post, "/slots", slot_body(@hana))
    assert_equal [ "swimming", 1 ], [ data["slot"]["sport"], data["notified"] ]
    assert_equal [ swimmer.id ], OutboxMessage.where(kind: "notify").map { _1.payload["to"] }.select { _1["type"] == "client" }.map { _1["id"] }.sort
  end

  test "a private session is booked from a package of its sport only" do
    swimmer = subscriber("private", "swimming")
    footballer = subscriber("private", "football")
    call(:get, "/slots/private_clients?sport=swimming&coachId=#{@sara.id}")
    assert_equal [ swimmer.id ], data["clients"].map { _1["id"] }
    call(:post, "/slots", slot_body(@hana, kind: "private", capacity: nil, clientId: footballer.id))
    assert_equal [ 409, "client cannot be booked" ], [ response.status, error ]
    call(:post, "/slots", slot_body(@hana, kind: "private", capacity: nil, clientId: swimmer.id))
    assert_response :created
  end

  test "a session is handed only to coaches who teach its sport" do
    slot = group_rule(@hana, "swimming").session_slots.order(:starts_at).first
    assert_equal [ "Sara" ], ProviderApp::SessionCoachChange.candidates(provider: @provider, slot: slot).map { _1[:name] }
    assert_raises(ApiError) { give_session(@provider, slot, by: @owner, to: @omar) }
  end

  # ---------------------------------------------------------------- packages

  test "a package is for one sport that someone here teaches" do
    call(:post, "/packages", package_body)
    assert_equal [ 400, "sport required" ], [ response.status, error ]
    call(:post, "/packages", package_body(sport: "tennis"))
    assert_equal [ 400, "sport not taught" ], [ response.status, error ]
    call(:post, "/packages", package_body(sport: "yoga"))
    assert_equal "yoga", data["package"]["sport"]
    call(:patch, "/packages/#{data['package']['id']}", package_body(name: "Renamed"))
    assert_equal %w[Renamed yoga], data["package"].values_at("name", "sport")
  end

  test "a package fits only in the times of its sport" do
    group_rule(@hana, "swimming")
    (2..5).each { |day| group_rule(@omar, "football", weekday: day) }
    call(:post, "/packages", package_body(sport: "football", sessionCount: 12))
    assert_response :created
    pkg = data["package"]["id"]
    call(:post, "/packages", package_body(sport: "swimming", sessionCount: 12))
    assert_equal [ 422, "package does not fit" ], [ response.status, error ]
    call(:patch, "/packages/#{pkg}", package_body(sport: "swimming", sessionCount: 12))
    assert_response :unprocessable_entity
  end

  # ---------------------------------------------------------------- changing sports

  def patch_coach(coach, sports) = call(:patch, "/coaches/#{coach.id}", { sports: sports })

  test "a coach can't drop a sport clients booked or hold a package of" do
    book!(group_rule(@omar, "football").session_slots.order(:starts_at).first)
    subscriber("group", "football")
    patch_coach(@omar, %w[tennis])
    assert_equal [ 409, "sport in use", 1, 1 ], [ response.status, error, *response.parsed_body.values_at("sessions", "packages") ]
    assert_equal %w[football], @omar.reload.sport_keys
    patch_coach(@omar, %w[football tennis])
    assert_response :ok
  end

  test "another coach who still teaches the sport keeps its packages usable" do
    subscriber("group", "swimming")
    patch_coach(@hana, %w[tennis])
    assert_response :ok
  end

  test "weekly times, empty sessions and packages follow a change of sports" do
    rule = group_rule(@omar, "football")
    pkg = package("group", "football")
    patch_coach(@omar, %w[tennis])
    assert_response :ok
    assert_equal [ "tennis", [ "tennis" ] ], [ rule.reload.sport_key, rule.session_slots.includes(:sport).map(&:sport_key).uniq ]
    pkg.reload
    assert_equal [ "football", true ], [ pkg.sport_key, pkg.archived_at.present? ], "nobody teaches football: the package is hidden, its sport kept"
    patch_coach(@omar, %w[football padel])
    first = sport_id("football") # football is before padel in the sports list
    assert_equal [ first, [ first ] ], [ rule.reload.sport_id, rule.session_slots.pluck(:sport_id).uniq ],
                 "several left: the coach's first sport by position, never empty"
  end

  test "a coach who stops one sport keeps teaching: its times and empty sessions take their first sport left" do
    mona = member("Mona", %w[padel swimming tennis])
    rule = group_rule(mona, "padel")
    patch_coach(mona, %w[swimming tennis])
    assert_response :ok
    first = sport_id("swimming") # swimming is before tennis in the sports list
    assert_equal [ first, [ first ] ], [ rule.reload.sport_id, rule.session_slots.pluck(:sport_id).uniq ]
  end

  test "a private package of one sport never covers a session of another, and one with no sport covers none" do
    swimmer = subscriber("private", "swimming")
    older = subscriber("private", "padel", sport_id: nil)
    eligible = ->(c, sport) { ProviderApp::SessionCreate.send(:eligible, @provider, c.id, nil, Time.current, sport_id(sport)).exists? }
    assert_equal [ true, false, false ], [ eligible.(swimmer, "swimming"), eligible.(swimmer, "padel"), eligible.(older, "swimming") ]
  end

  test "a gym has no sport to say" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "approved")
    assert_equal [ [], [], nil ], [ ProviderApp::SessionSport.choices(gym, nil), ProviderApp::SessionSport.package_choices(gym),
                                    ProviderApp::SessionSport.for_session(gym, nil, "yoga") ]
  end
end
