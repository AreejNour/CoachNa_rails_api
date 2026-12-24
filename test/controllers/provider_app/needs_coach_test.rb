require "test_helper"

# A4 Task 7: GET /provider/sessions/needs-coach — booked sessions ahead with no coach yet, for the academy's owner.
class ProviderApp::NeedsCoachTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", schedule_by: "branch"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Maadi", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH, is_owner: true, status: "active", coaches: false)
    @sara = give_sports(GymUser.create!(provider: @academy, name: "Sara", phone: "+201012370001", password_hash: HASH, status: "active"), "swimming")
    CoachBranch.create!(gym_user: @sara, branch: @branch)
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @seq = 0
  end

  teardown { travel_back }

  # `held`: seats held while paying (pending_payment), counted in booked_count like the writers do.
  def slot_at(at, coach: nil, booked: 1, held: 0, status: "open")
    slot = SessionSlot.create!(provider: @academy, branch: @branch, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 6,
                               coach_id: coach&.id, booked_count: booked + held, status: status, sport_id: sport_id("swimming"))
    ([ "booked" ] * booked + [ "pending_payment" ] * held).each do |state|
      @seq += 1
      client = Client.create!(phone: format("+2010888%05d", @seq), password_hash: HASH, full_name: "Nour Ali")
      Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, party_size: 1, status: state,
                      hold_expires_at: (Time.current + 15.minutes if state == "pending_payment"))
    end
    slot
  end

  def listed(headers: @headers)
    get "/provider/sessions/needs-coach", headers: headers, as: :json
    response.parsed_body.dig("data", "sessions")
  end

  test "lists booked sessions ahead with no coach, soonest first, until a coach is put on one" do
    later = slot_at(Time.utc(2030, 12, 6, 8, 0), booked: 2)
    sooner = slot_at(Time.utc(2030, 12, 5, 8, 0))
    slot_at(Time.utc(2030, 12, 5, 9, 0), coach: @sara)            # has a coach
    slot_at(Time.utc(2030, 12, 5, 10, 0), booked: 0)             # nobody booked
    slot_at(Time.utc(2030, 11, 30, 8, 0))                         # past
    slot_at(Time.utc(2030, 12, 7, 8, 0), status: "cancelled")    # cancelled

    rows = listed
    assert_response :ok
    assert_equal [ sooner.id, later.id ], rows.pluck("slotId")
    row = rows.last
    assert_nil row["coach"]
    assert_equal 2, row["bookedCount"]
    assert_equal({ "id" => @branch.id, "name" => "Maadi" }, row["branch"])
    assert_equal "swimming", row["sport"]
    assert_equal "group", row["kind"]
    assert_equal "open", row["status"]
    assert_equal later.starts_at.iso8601, row["startsAt"]
    assert_equal later.ends_at.iso8601, row["endsAt"]

    post "/provider/sessions/#{sooner.id}/coach", params: { coachId: @sara.id }, headers: @headers, as: :json
    assert_response :ok
    assert_equal [ later.id ], listed.pluck("slotId")
  end

  test "a session with only a seat held while paying is not booked yet: not listed until the payment books it" do
    held = slot_at(Time.utc(2030, 12, 5, 8, 0), booked: 0, held: 1)
    both = slot_at(Time.utc(2030, 12, 6, 8, 0), booked: 1, held: 1)

    assert_equal [ both.id ], listed.pluck("slotId")
    Booking.where(slot_id: held.id).update_all(status: "booked", hold_expires_at: nil)
    assert_equal [ held.id, both.id ], listed.pluck("slotId")
  end

  test "one query, for one session or many" do
    [ 1, 12 ].each do |count|
      SessionSlot.where(provider: @academy).find_each { Booking.where(slot_id: _1.id).delete_all; _1.delete }
      count.times { |i| slot_at(Time.utc(2030, 12, 5, 8, 0) + i.days) }
      sent = []
      counter = ->(*, payload) { sent << payload[:sql] unless payload[:name] == "SCHEMA" }
      found = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        ProviderApp::NeedsCoachContext.load(provider_id: @academy.id).map { ProviderApp::SessionRowDto.call(_1, nil) }
      end
      assert_equal count, found.size
      assert_equal 1, sent.size, sent.join("\n")
    end
  end

  test "an academy coach and a private coach can't read it" do
    get "/provider/sessions/needs-coach", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }, as: :json
    assert_response :forbidden
    trainer = Provider.create!(name: "PT", kind: "trainer", status: "approved")
    me = GymUser.create!(provider: trainer, name: "PT", phone: "+201012370055", password_hash: HASH, is_owner: true, status: "active")
    get "/provider/sessions/needs-coach", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(me.id)}" }, as: :json
    assert_response :forbidden
  end
end
