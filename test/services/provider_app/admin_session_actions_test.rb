require "test_helper"
require "support/give_session"

# Session cancel / move / coach change done by a CoachNa admin instead of the provider owner.
class ProviderApp::AdminSessionActionsTest < ActiveSupport::TestCase
  include ChangesSessions

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, status: "active", coaches: true)
    @sara = member("Sara", "+201012370001")
    @omar = member("Omar", "+201012370002")
    [ @owner, @sara, @omar ].each { CoachBranch.create!(gym_user: _1, branch: @branch) }
    @start = Time.utc(2030, 12, 15, 15, 0)
    @slot = slot(coach: @sara)
    @client = Client.create!(phone: "+201088800001", password_hash: HASH, full_name: "Nour Ali", email: "nour@example.com")
    Booking.create!(client: @client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
  end

  teardown { travel_back }

  def member(name, phone) = GymUser.create!(provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active")

  def slot(coach: nil, kind: "private")
    SessionSlot.create!(provider: @academy, branch: @branch, kind: kind, starts_at: @start, ends_at: @start + 1.hour,
                        capacity: 3, coach_id: coach&.id)
  end

  def pushes = OutboxMessage.where(kind: "push").map(&:payload).select { _1.dig("recipient", "type") == "provider" }

  # Notification requests (`notify` rows) of one type; their words are the Node catalog's (src/notify/catalog/sessions.ts).
  def asked(type) = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload).select { _1["type"] == type }
  def asked_ids(type) = asked(type).map { _1.dig("to", "id") }

  def cancel(actor, target = @slot, leaving: false) = cancel_session(@academy, target, by: actor, reason: "x", leaving: leaving)
  def move(actor, target = @slot) = move_session(@academy, target, by: actor, at: "2030-12-16T15:00:00Z")
  def recoach(actor, to, target = @slot) = give_session(@academy, target, by: actor, to: to)

  test "admin cancels: flag + admin id, clients notified as usual, owner and coach pushed once each" do
    assert_difference -> { asked("session.cancelled.client").size }, 1 do
      result = cancel(@admin, leaving: true)
      assert_equal 1, result.notified
      assert_equal true, result.session.cancelled_by_admin
    end
    @slot.reload
    assert_equal "cancelled", @slot.status
    assert_equal @admin.id, @slot.cancelled_by
    assert @slot.cancelled_by_admin
    assert_equal [ @owner.id, @sara.id ], asked_ids("session.cancelled.staff_by_admin")
    assert_empty pushes
    assert_empty asked("session.cancelled.staff")
    request = asked("session.cancelled.staff_by_admin").first
    assert_equal [ %w[in_app push], { "type" => "provider", "id" => @owner.id }, { "slotId" => @slot.id }, { "startsAt" => "2030-12-15T15:00:00.000Z", "coachId" => @sara.id } ],
                 request.values_at("channels", "to", "refs", "facts")
    assert_equal [ %w[in_app push email whatsapp], { "startsAt" => "2030-12-15T15:00:00.000Z", "coachId" => @sara.id, "reason" => "x", "chooseInstead" => false } ],
                 asked("session.cancelled.client").sole.values_at("channels", "facts")
  end

  test "an admin can't cancel with clients booked, unless the coach is leaving or the provider is deactivated" do
    error = assert_raises(ApiError) { cancel(@admin) }
    assert_equal [ 422, "new time required" ], [ error.status, error.message ]
    assert_equal "open", @slot.reload.status
    @academy.update!(status: "deactivated")
    assert_equal 1, cancel(@admin).notified
    assert_not @slot.reload.cancelled_coach_leaving
  end

  test "owner as the coach gets a single admin push (NULL coach and private coach)" do
    own = slot(coach: nil, kind: "group")
    own.update_columns(starts_at: @start + 1.day, ends_at: @start + 1.day + 1.hour)
    cancel(@admin, own)
    assert_equal [ @owner.id ], asked_ids("session.cancelled.staff_by_admin")
    assert_equal @owner.id, asked("session.cancelled.staff_by_admin").sole.dig("facts", "coachId")
    assert_empty pushes
  end

  test "removed coach is skipped" do
    @sara.update!(status: "removed")
    cancel(@admin, leaving: true)
    assert_equal [ @owner.id ], asked_ids("session.cancelled.staff_by_admin")
  end

  test "admin moves: flag + admin id, owner and coach told once each" do
    assert_difference -> { asked("session.rescheduled.client").size }, 1 do
      result = move(@admin)
      assert_equal true, result.session.rescheduled_by_admin
    end
    @slot.reload
    assert_equal @admin.id, @slot.rescheduled_by
    assert @slot.rescheduled_by_admin
    assert_equal Time.utc(2030, 12, 16, 15), @slot.starts_at
    assert_equal [ @owner.id, @sara.id ], asked_ids("session.rescheduled.staff_by_admin")
    assert_equal [ { "startsAt" => "2030-12-16T15:00:00.000Z", "branchId" => @branch.id, "coachId" => @sara.id } ] * 2,
                 asked("session.rescheduled.staff_by_admin").pluck("facts")
    assert_empty asked("session.rescheduled.staff")
    assert_empty pushes
  end

  test "admin changes coach: old and new coach keep their notice, owner gets the admin one, nobody twice" do
    assert_difference -> { asked("session.coach_changed.client").size }, 1 do
      result = recoach(@admin, @omar)
      assert_equal true, result.session.coach_changed_by_admin
    end
    @slot.reload
    assert_equal @omar.id, @slot.coach_id
    assert_equal @admin.id, @slot.coach_changed_by
    assert @slot.coach_changed_by_admin
    assert_equal [ @omar.id ], asked_ids("session.assigned.staff")
    assert_equal [ @sara.id ], asked_ids("session.unassigned.staff")
    assert_equal [ @owner.id ], asked_ids("session.coach_changed.staff_by_admin")
    assert_equal @omar.id, asked("session.coach_changed.staff_by_admin").sole.dig("facts", "coachId")
    assert_empty pushes
  end

  test "admin changes coach to the owner: owner is told once" do
    recoach(@admin, @owner)
    assert_equal [ @owner.id ], asked_ids("session.assigned.staff")
    assert_equal [ @sara.id ], asked_ids("session.unassigned.staff")
    assert_empty asked("session.coach_changed.staff_by_admin")
  end

  test "owner actor: no admin flag and no admin push" do
    empty = slot(coach: @sara)
    empty.update_columns(starts_at: @start + 4.days, ends_at: @start + 4.days + 1.hour)
    cancel(@owner, empty)
    s2 = slot(coach: @sara)
    s2.update_columns(starts_at: @start + 2.days, ends_at: @start + 2.days + 1.hour)
    move(@owner, s2)
    s3 = slot(coach: @sara)
    s3.update_columns(starts_at: @start + 3.days, ends_at: @start + 3.days + 1.hour)
    recoach(@owner, @omar, s3)
    [ empty, s2, s3 ].each(&:reload)
    assert_not empty.cancelled_by_admin
    assert_not s2.rescheduled_by_admin
    assert_not s3.coach_changed_by_admin
    assert_equal @owner.id, empty.cancelled_by
    assert_empty pushes
    %w[session.cancelled.staff_by_admin session.rescheduled.staff_by_admin session.coach_changed.staff_by_admin].each { assert_empty asked(_1) }
    assert_equal [ @sara.id ], asked_ids("session.cancelled.staff")
    assert_equal [ @sara.id ], asked_ids("session.rescheduled.staff")
    assert_equal [ @sara.id ], asked_ids("session.unassigned.staff")
  end
end
