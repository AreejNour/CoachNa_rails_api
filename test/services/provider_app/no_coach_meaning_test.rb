require "test_helper"

# A4 Task 1: at an academy a weekly time or session with no coach (coach_id NULL) is "the academy will choose": nobody's, never
# the owner's. The owner's own carry the owner's id. At a private coach nothing changes: no coach is the trainer.
class ProviderApp::NoCoachMeaningTest < ActiveSupport::TestCase
  BEFORE = Rails.root.join("test/fixtures/files/a4_no_coach_before.json")
  AT = Time.zone.parse("2027-01-10T09:00:00+02:00")

  setup { travel_to AT }

  def fixed_id(name)
    h = Digest::MD5.hexdigest("a4-no-coach:#{name}")
    "#{h[0, 8]}-#{h[8, 4]}-4#{h[13, 3]}-8#{h[17, 3]}-#{h[20, 12]}"
  end

  def place(kind: "academy", name: "Swim Academy")
    provider = Provider.create!(id: fixed_id("#{name}:place"), name: name, kind: kind, status: "approved")
    provider.sport_ids = [ sport_id("swimming") ]
    branch = Branch.create!(id: fixed_id("#{name}:branch"), provider: provider, name: "Main", status: "active")
    members = (kind == "academy" ? %w[Owner Sara Omar] : %w[Trainer]).map.with_index do |who, i|
      GymUser.create!(id: fixed_id("#{name}:#{who}"), provider: provider, name: who, phone: format("+2010%03d%05d", name.sum % 1000, i), password_hash: "x",
                      is_owner: i.zero?, coaches: true, status: "active").tap do
        _1.sport_ids = [ sport_id("swimming") ]
        _1.coach_branches.create!(branch_id: branch.id) if kind == "academy"
      end
    end
    [ provider, branch, *members ]
  end

  def slot(provider, branch, coach_id, at, key: SecureRandom.uuid, **attrs)
    SessionSlot.create!({ id: fixed_id("slot:#{key}"), provider: provider, branch: branch, coach_id: coach_id, kind: "private", starts_at: at, ends_at: at + 1.hour,
                          capacity: 1, sport_id: sport_id("swimming"), created_at: AT, updated_at: AT }.merge(attrs))
  end

  def book(slot, key, status: "booked", **attrs)
    client = Client.create!(id: fixed_id("client:#{key}"), phone: format("+2011%08d", Digest::MD5.hexdigest(key.to_s).to_i(16) % 100_000_000), password_hash: "x", full_name: "Client #{key}")
    Booking.create!(id: fixed_id("booking:#{key}"), client: client, slot: slot, provider: slot.provider, subscription_id: fixed_id("sub:#{key}"), party_size: 1,
                    status: status, created_at: AT, **attrs)
  end

  def json(value) = JSON.parse(JSON.generate(value))

  C_KEYS = %w[decided openTime place decidedAt decidedBy].freeze

  def without_new_keys(value)
    case value
    # coachToBeChosen is A4's; decided/openTime/place/decidedAt/decidedBy are C's (0134), not in the captured "before".
    # setId/setPlace are the sets plan's (0136, 2026-12-24). A booking's source is quick book link M2's (2026-12-25).
    when Hash then value.except("coachToBeChosen", *C_KEYS, "setId", "setPlace", "source").transform_values { without_new_keys(_1) }
    when Array then value.map { without_new_keys(_1) }
    else value
    end
  end

  # A per-coach academy. `owners_rows`: :null (the code before A4: the owner's own rows had no coach) or :id (now).
  def comparison_answers(owners_rows)
    provider, branch, owner, sara, omar = place
    owner_coach = owners_rows == :null ? nil : owner.id
    rand = Random.new(20_261_223)
    fixed = [
      [ owner_coach, 2.days, {}, %w[booked] ],
      [ sara.id, 2.days, { kind: "group", capacity: 4 }, %w[booked booked] ],
      [ owner_coach, -3.days, { status: "cancelled", cancelled_at: AT - 4.days, cancelled_by: owner.id }, %w[cancelled_staff] ],
      [ owner_coach, -2.days, { finished_at: AT - 2.days + 2.hours, finished_by: "owner" }, %w[booked] ],
      [ omar.id, -1.day, { finished_at: AT - 1.day + 2.hours, finished_by: "coach" }, %w[booked cancelled_client] ]
    ]
    random = Array.new(30) do |i|
      coach = [ owner_coach, sara.id, omar.id ][rand.rand(3)]
      days = rand.rand(-20..20)
      attrs = rand.rand(2).zero? ? {} : { kind: "group", capacity: 5 }
      attrs[:finished_at] = AT + days.days + 2.hours if days.negative? && rand.rand(3).positive?
      attrs.merge!(status: "cancelled", cancelled_at: AT + days.days - 1.hour, cancelled_by: owner.id) if days.negative? && attrs[:finished_at].nil?
      [ coach, days.days + rand.rand(8..20).hours - 9.hours + i.minutes, attrs, Array.new(rand.rand(0..2)) { %w[booked cancelled_client][rand.rand(2)] } ]
    end
    slots = (fixed + random).each_with_index.map do |(coach, offset, attrs, seats), i|
      s = slot(provider, branch, coach, AT + offset, key: "cmp#{i}", **attrs)
      seats.each_with_index do |seat, j|
        extra = { "cancelled_client" => { status: "cancelled", cancelled_by: "client", cancelled_at: AT - 1.hour },
                  "cancelled_staff" => { status: "cancelled", cancelled_by: "staff", cancelled_at: AT - 4.days } }.fetch(seat, {})
        book(s, "cmp#{i}-#{j}", **extra)
      end
      s.update_columns(booked_count: s.bookings.where(status: "booked").count)
      s
    end
    window = (AT - 30.days)..(AT + 30.days)
    list = ->(**o) { ProviderApp::SessionListDto.new(ProviderApp::SessionListContext.load(provider_id: provider.id, window: window, **o)).as_json }
    history = ->(f) { ProviderApp::SessionHistory.call(provider: provider, scope: provider.session_slots, filters: f) }
    json(
      list: list.call, list_owner: list.call(coach_id: owner.id), list_sara: list.call(coach_id: sara.id), list_added: list.call(added: true),
      history: history.call({}), history_owner: history.call({ coach_id: owner.id }), history_q_owner: history.call({ q: "Owner" }),
      history_sara: history.call({ coach_id: sara.id }),
      calendar_owner: ProviderApp::CoachCalendar.slots(provider, owner.id, except: slots[1]).order(:starts_at, :id).pluck(:id),
      taken_owner: ProviderApp::CoachCalendar.taken(provider, owner.id, except: slots[1]).order(:starts_at, :id).pluck(:id),
      busy_owner: ProviderApp::SessionReschedule.busy(slot: slots[1], coach_id: owner.id),
      busy_own: ProviderApp::SessionReschedule.busy(slot: slots[0]),
      one: ProviderApp::SessionDetail.call(provider: provider, slot: provider.session_slots.includes(:branch, :coach, :rule, :sport, bookings: %i[client child replacement_requests]).find(slots[0].id), viewer: owner).except(:changes, :reviews)
    )
  end

  test "comparison: a per-coach academy whose owner's rows carry the owner's id answers as before, when they were NULL" do
    if ENV["A4_CAPTURE_BEFORE"]
      File.write(BEFORE, JSON.pretty_generate(comparison_answers(:null)))
      skip "captured"
    end
    before = JSON.parse(File.read(BEFORE))
    after = comparison_answers(:id)
    assert_operator before["list"]["sessions"].size, :>, 10
    assert_operator before["history"]["sessions"].size, :>, 5
    assert_operator before["calendar_owner"].size, :>, 3
    before.each_key { |key| assert_equal before[key], without_new_keys(after[key]), key }
  end

  # ---- the owner's own sessions carry the owner's id

  test "a single session the owner adds for themself is stored with the owner's id and is on the owner's calendar; at a private coach still NULL" do
    provider, branch, owner = place
    at = AT + 2.days
    params = { branchId: branch.id, kind: "private", startsAt: at.iso8601, endsAt: (at + 1.hour).iso8601, sport: "swimming" }
    attrs = ProviderApp::SlotParams.parse(params, provider: provider)
    assert_equal owner.id, attrs[:coach_id]
    made = ProviderApp::SessionCreate.call(provider: provider, attrs: attrs.merge(audience: "mixed"), created_by: owner)[:slot]
    assert_equal owner.id, made.reload.coach_id
    other = slot(provider, branch, owner.id, at + 3.hours)
    assert_includes ProviderApp::CoachCalendar.slots(provider, owner.id, except: other).pluck(:id), made.id

    trainer_place, trainer_branch = place(kind: "trainer", name: "Coach Hany")
    assert_nil ProviderApp::SlotParams.parse(params.merge(branchId: trainer_branch.id), provider: trainer_place)[:coach_id]
  end

  test "a session given to the owner, or moved to the owner, stores the owner's id" do
    provider, branch, owner, sara = place
    given = slot(provider, branch, sara.id, AT + 2.days)
    change = ProviderApp::SessionChangeDto.new(ProviderApp::SessionChangeContext.load(provider_id: provider.id, session_id: given.id, coach_id: owner.id),
                                               provider: provider, now: AT)
    assert_equal owner.id, ProviderApp::SessionService.give(change, by: owner, note: nil).values[:coach_id]
  end

  test "rescheduling: the owner's busy hours are their own sessions, never a session with no coach" do
    provider, branch, owner, sara = place
    own = slot(provider, branch, owner.id, AT + 2.days, kind: "group", capacity: 3)
    nobody = slot(provider, branch, nil, AT + 3.days, kind: "group", capacity: 3)
    moving = slot(provider, branch, sara.id, AT + 4.days)
    busy = ProviderApp::SessionReschedule.busy(slot: moving, coach_id: owner.id).map { _1[:startsAt] }
    assert_equal [ own.starts_at.iso8601 ], busy
    assert_empty ProviderApp::SessionReschedule.busy(slot: nobody), "a session with no coach has nobody's calendar"
  end

  # ---- no coach at an academy: the academy will choose

  test "a session with no coach is not on the owner's calendar and doesn't clash with the owner's sessions" do
    provider, branch, owner = place
    nobody = slot(provider, branch, nil, AT + 2.days, kind: "group", capacity: 4)
    own = slot(provider, branch, owner.id, AT + 5.days, kind: "group", capacity: 4)
    refute_includes ProviderApp::CoachCalendar.slots(provider, owner.id, except: own).pluck(:id), nobody.id
    assert_nil ProviderApp::CoachCalendar.clash(provider, owner.id, nobody.starts_at, nobody.ends_at, except: own)
    assert_nil ProviderApp::CoachCalendar.clash(provider, nil, own.starts_at, own.ends_at, except: nobody)

    at = nobody.starts_at
    attrs = { branch_id: branch.id, coach_id: owner.id, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 4, audience: "mixed", sport_id: sport_id("swimming") }
    assert ProviderApp::SessionCreate.call(provider: provider, attrs: attrs, created_by: owner)[:slot].persisted?, "the owner at the same hour: no clash"

    change = ProviderApp::SessionChangeContext.load(provider_id: provider.id, session_id: nobody.id, starts_at: own.starts_at)
    assert_nil change.coach
    assert_empty change.at_that_hour
  end

  test "the coach app's row: no coach and to be chosen; the owner's own row names the owner" do
    provider, branch, owner = place
    nobody = slot(provider, branch, nil, AT + 2.days)
    own = slot(provider, branch, owner.id, AT + 3.days)
    [ nobody, own ].each_with_index { book(_1, "row#{_2}") }
    rows = ProviderApp::SessionListDto.new(ProviderApp::SessionListContext.load(provider_id: provider.id, window: AT..(AT + 9.days))).as_json[:sessions]
    assert_equal [ nil, owner.id ], rows.map { _1[:coach]&.dig(:id) }
    assert_equal [ true, false ], rows.map { _1[:coachToBeChosen] }
  end

  test "filters for the owner leave out sessions with no coach: the list, the history, results" do
    provider, branch, owner = place
    nobody = slot(provider, branch, nil, AT + 2.days)
    own = slot(provider, branch, owner.id, AT + 3.days)
    done_nobody = slot(provider, branch, nil, AT - 2.days, finished_at: AT - 1.day)
    done_own = slot(provider, branch, owner.id, AT - 3.days, finished_at: AT - 2.days)
    [ nobody, own, done_nobody, done_own ].each_with_index { book(_1, "f#{_2}") }
    listed = ProviderApp::SessionListContext.load(provider_id: provider.id, window: (AT - 9.days)..(AT + 9.days), coach_id: owner.id).sessions.map(&:id)
    assert_equal [ done_own.id, own.id ], listed
    history = ProviderApp::SessionHistory.call(provider: provider, scope: provider.session_slots, filters: { coach_id: owner.id })
    assert_equal [ done_own.id ], history[:sessions].map { _1[:slotId] }
    by_name = ProviderApp::SessionHistory.call(provider: provider, scope: provider.session_slots, filters: { q: "Owner" })
    assert_equal [ done_own.id ], by_name[:sessions].map { _1[:slotId] }
    assert_equal [ true ], ProviderApp::SessionHistory.call(provider: provider, scope: provider.session_slots, filters: {})[:sessions]
                                                       .select { _1[:slotId] == done_nobody.id }.map { _1[:coachToBeChosen] }
  end

  test "coach_takes_clients(academy, NULL, sport): the academy can serve the sport when its set is approved" do
    provider, = place
    ask = -> { ActiveRecord::Base.lease_connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT coach_takes_clients(?, NULL, ?)", provider.id, sport_id("swimming") ])) }
    ProviderSport.where(provider_id: provider.id).update_all(documents_approved: false)
    assert_equal false, ask.call
    ProviderSport.where(provider_id: provider.id).update_all(documents_approved: true)
    assert_equal true, ask.call
  end

  # ---- a private coach: no coach is still the trainer

  test "at a private coach a session with no coach is the trainer's: named, on the calendar, in the filter" do
    provider, branch, trainer = place(kind: "trainer", name: "Coach Hany")
    nobody = slot(provider, branch, nil, AT + 2.days, kind: "group", capacity: 3)
    other = slot(provider, branch, nil, AT + 3.days)
    book(nobody, "t0")
    assert_includes ProviderApp::CoachCalendar.slots(provider, nil, except: other).pluck(:id), nobody.id
    assert_includes ProviderApp::CoachCalendar.slots(provider, trainer.id, except: other).pluck(:id), nobody.id
    assert_equal nobody.id, ProviderApp::CoachCalendar.clash(provider, nil, nobody.starts_at, nobody.ends_at, except: other)&.id
    loaded = ProviderApp::SessionListContext.load(provider_id: provider.id, window: AT..(AT + 9.days), coach_id: trainer.id)
    row = ProviderApp::SessionListDto.new(loaded).as_json[:sessions].sole
    assert_equal [ trainer.id, false ], [ row[:coach][:id], row[:coachToBeChosen] ]
    assert_equal trainer.id, ProviderApp::SessionChangeContext.load(provider_id: provider.id, session_id: nobody.id).coach&.id
  end
end
