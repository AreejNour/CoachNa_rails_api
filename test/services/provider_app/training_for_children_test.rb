require "test_helper"

# Sessions for a client's child: who is told, who can be booked, and what the coach sees on the roster.
class ProviderApp::TrainingForChildrenTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  SVC = ProviderApp::SessionAudienceClients

  setup do
    @provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @owner = GymUser.create!(provider: @provider, name: "Omar", phone: "+201088800001", password_hash: HASH, is_owner: true, status: "active")
    @branch = Branch.create!(provider: @provider, name: "Maadi", status: "active", gender_policy: "mixed", working_hours: {})
    CoachBranch.create!(gym_user: @owner, branch: @branch)
    give_sports(@owner, "swimming")
    @parent = Client.create!(phone: "+201088800002", password_hash: HASH, full_name: "Sara Ali", email: "sara@example.com")
    @youssef = child("Youssef", "male", 8, allergies: [ "peanuts" ], coach_note: "Inhaler in bag")
    @layan = child("Layan", "female", 12)
    @private = ProviderPackage.create!(sport_id: sport_id("swimming"), provider: @provider, name: "Private", duration_days: 30, price_piastres: 80_000,
                                       session_count: 8, booking_type: "private")
  end

  def child(name, gender, years, **attrs)
    ClientChild.create!(client: @parent, first_name: name, gender: gender, date_of_birth: ClientChild.today.prev_year(years) - 30, **attrs)
  end

  def sub(child: nil, used: 0)
    Subscription.create!(client: @parent, child: child, partner_type: "training", provider_id: @provider.id,
                         provider_package_id: @private.id, sport_id: @private.sport_id, status: "active", price_piastres: 80_000, commission_percent: 10,
                         commission_piastres: 8_000, starts_at: 1.day.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: used)
  end

  # B: the place's one age range for all sports (nil = no rules: kids sessions only), private and group, with adults unless said.
  def ages(min, max, with_adults: true)
    ProviderAgeRule.where(provider_id: @provider.id).delete_all
    ProviderAgeRule.create!(provider: @provider, min_age: min, max_age: max, private_ok: true, group_ok: true, with_adults_ok: with_adults) if min
  end
  def names(audience) = SVC.private_clients(provider: @provider, audience: audience).map { _1[:name] }
  def told(audience) = SVC.told(provider: @provider, kind: "private", audience: audience).map { _1[:client_id] }

  def create(person, audience: "kids")
    starts = 2.days.from_now.change(usec: 0)
    ProviderApp::SessionCreate.call(
      provider: @provider, created_by: @owner, client_id: person,
      attrs: { branch_id: @branch.id, coach_id: nil, kind: "private", starts_at: starts, ends_at: starts + 1.hour, capacity: 1, audience: audience,
               sport_id: sport_id("swimming") }
    )
  end

  test "age counts whole years up to the birthday" do
    c = ClientChild.new(date_of_birth: Date.new(2018, 3, 14))
    assert_equal 7, c.age(Date.new(2026, 3, 13))
    assert_equal 8, c.age(Date.new(2026, 3, 14))
  end

  test "each person with a package is listed on their own" do
    sub(used: 1)
    sub(child: @youssef, used: 3)
    list = SVC.private_clients(provider: @provider, audience: "kids")
    assert_equal [ "Sara Ali", "Youssef (Sara Ali)" ], list.map { _1[:name] }
    assert_equal [ 7, 5 ], list.map { _1[:sessions_left] }
    assert_equal [ @parent.id, "#{@parent.id}:#{@youssef.id}" ], list.map { _1[:id] }
  end

  test "a child suits a kids session, and other sessions only within an age range that allows sessions with adults" do
    sub(child: @youssef)
    sub(child: @layan)
    assert_equal [ "Layan (Sara Ali)", "Youssef (Sara Ali)" ], names("kids")
    assert_empty names("mixed")
    assert_empty told("mixed")

    ages(5, 14)
    assert_equal [ "Layan (Sara Ali)", "Youssef (Sara Ali)" ], names("mixed")
    assert_equal [ "Layan (Sara Ali)" ], names("women")
    assert_equal [ "Youssef (Sara Ali)" ], names("men")
    assert_equal [ @parent.id ], told("mixed"), "the parent is told once"

    ages(5, 10)
    assert_equal [ "Youssef (Sara Ali)" ], names("kids")

    ages(5, 14, with_adults: false)
    assert_empty names("mixed")
    assert_equal [ "Layan (Sara Ali)", "Youssef (Sara Ali)" ], names("kids")
  end

  test "booking a child draws from the child's package and tells the parent" do
    mine = sub
    his = sub(child: @youssef)
    result = create("#{@parent.id}:#{@youssef.id}")
    booking = Booking.find_by!(slot_id: result[:slot].id)
    assert_equal [ @youssef.id, his.id, @parent.id ], [ booking.child_id, booking.subscription_id, booking.client_id ]
    assert_equal [ 0, 1 ], [ mine.reload.sessions_used, his.reload.sessions_used ]
    assert_equal "Youssef", result[:booked_name]
    # Told through Notify (Task 12b); Node names the child from the booking ("Omar booked Youssef a private session").
    told = OutboxMessage.where(kind: "notify").map(&:payload).select { _1["type"] == "session.booked_by_staff.client" }.sole
    assert_equal [ @parent.id, { "bookingId" => booking.id } ], [ told.dig("to", "id"), told["refs"] ]
  end

  test "a child without a package, too old, deleted or of another family cannot be booked" do
    sub
    error = ->(id) { assert_raises(ApiError) { create(id) }.message }
    assert_equal "client cannot be booked", error.call("#{@parent.id}:#{@youssef.id}")
    sub(child: @layan)
    ages(5, 10)
    assert_equal "client cannot be booked", error.call("#{@parent.id}:#{@layan.id}")
    ages(nil, nil)
    other = Client.create!(phone: "+201088800003", password_hash: HASH, full_name: "Other", email: "o@example.com")
    assert_equal "client cannot be booked", error.call("#{other.id}:#{@layan.id}")
    @layan.update!(deleted_at: Time.current)
    assert_equal "client cannot be booked", error.call("#{@parent.id}:#{@layan.id}")
    assert_equal 0, Booking.count
  end

  def listed_booking
    loaded = ProviderApp::SessionListContext.load(provider_id: @provider.id, window: ProviderApp::SessionListInputValidator.window(30))
    ProviderApp::SessionListDto.new(loaded).as_json[:sessions].first[:bookings].first
  end

  test "the roster names the child, whose child it is and what the coach should know" do
    sub(child: @youssef)
    create("#{@parent.id}:#{@youssef.id}")
    row = listed_booking
    assert_equal "Youssef", row[:clientFirstName]
    assert_equal({ firstName: "Youssef", age: 8, gender: "male", parentFirstName: "Sara", allergies: [ "peanuts" ],
                   healthConditions: nil, note: "Inhaler in bag", peopleOfDetermination: false }, row[:child])
  end

  test "an adult's booking has no child" do
    sub
    create(@parent.id, audience: "mixed")
    row = listed_booking
    assert_equal [ "Sara", nil ], [ row[:clientFirstName], row[:child] ]
  end

  test "a moved session keeps the child" do
    sub(child: @youssef)
    slot = create("#{@parent.id}:#{@youssef.id}")[:slot]
    booking = Booking.find_by!(slot_id: slot.id)
    booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
    slot.update!(booked_count: 0)
    starts = 4.days.from_now.change(usec: 0)
    req = SessionReplacementRequest.create!(booking_id: booking.id, provider_id: @provider.id, client_id: @parent.id, requested_by_type: "client",
                                            requested_by_id: @parent.id, starts_at: starts, ends_at: starts + 1.hour, status: "pending",
                                            early: true, cancel_kind: "client")
    assert_equal "Youssef", ProviderApp::Replacement.list(provider: @provider, gym_user: @owner)[:requests].first[:childName]
    result = ProviderApp::Replacement.answer(provider: @provider, gym_user: @owner, id: req.id, action: "accept")
    assert_equal "Youssef", result[:slot][:bookings].first[:clientFirstName]
    assert_equal @youssef.id, Booking.find(req.reload.new_booking_id).child_id
  end

  test "an age range is whole years from 1 to 17, the youngest first" do
    [ [ 5, nil ], [ nil, 5 ], [ 0, 5 ], [ 5, 18 ], [ 9, 8 ] ].each do |min, max|
      assert_raises(ActiveRecord::NotNullViolation, ActiveRecord::StatementInvalid, "#{min.inspect}-#{max.inspect}") do
        ProviderAgeRule.transaction(requires_new: true) do
          ProviderAgeRule.create!(provider: @provider, min_age: min, max_age: max, private_ok: true, group_ok: true)
        end
      end
    end
    ages(8, 8)
    assert_equal [ [ 8, 8 ] ], ProviderAgeRule.where(provider_id: @provider.id).pluck(:min_age, :max_age)
  end
end
