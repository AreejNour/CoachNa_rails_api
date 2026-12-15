require "test_helper"

# Session cancel / move / coach change done by a CoachNa admin instead of the provider owner.
class ProviderApp::AdminSessionActionsTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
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

  def recipients(type_title) = pushes.select { _1.dig("title", "en") == type_title }.map { _1.dig("recipient", "id") }

  def cancel(actor, target = @slot, **how) = ProviderApp::SessionCancellation.call(provider: @academy, slot: target, cancelled_by: actor, reason: "x", **how)
  def move(actor, target = @slot) = ProviderApp::SessionReschedule.call(provider: @academy, slot: target, moved_by: actor, starts_at: "2030-12-16T15:00:00Z")
  def recoach(actor, to, target = @slot) = ProviderApp::SessionCoachChange.call(provider: @academy, slot: target, changed_by: actor, coach_id: to.id)

  test "admin cancels: flag + admin id, clients notified as usual, owner and coach pushed once each" do
    assert_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.where(kind: "email").count } ], 1 do
      result = cancel(@admin, coach_leaving: true)
      assert_equal 1, result[:notified]
      assert_equal true, result[:session][:cancelledByAdmin]
    end
    @slot.reload
    assert_equal "cancelled", @slot.status
    assert_equal @admin.id, @slot.cancelled_by
    assert @slot.cancelled_by_admin
    assert_equal [ @owner.id, @sara.id ].sort, recipients("CoachNa admin cancelled your session").sort
    assert_equal 2, pushes.size
    push = pushes.first
    assert_equal "ألغى فريق كوتشنا حصتك", push.dig("title", "ar")
    assert_equal({ "screen" => "provider_sessions", "slotId" => @slot.id, "coachId" => @sara.id }, push["data"])
    assert_match(/\APrivate · .+ · Main\z/, push.dig("body", "en"))
  end

  test "an admin can't cancel with clients booked, unless the coach is leaving or the provider is deactivated" do
    error = assert_raises(ApiError) { cancel(@admin) }
    assert_equal [ 422, "new time required" ], [ error.status, error.message ]
    assert_equal "open", @slot.reload.status
    @academy.update!(status: "deactivated")
    assert_equal 1, cancel(@admin)[:notified]
    assert_not @slot.reload.cancelled_coach_leaving
  end

  test "owner as the coach gets a single admin push (NULL coach and private coach)" do
    own = slot(coach: nil, kind: "group")
    own.update_columns(starts_at: @start + 1.day, ends_at: @start + 1.day + 1.hour)
    cancel(@admin, own)
    assert_equal [ @owner.id ], recipients("CoachNa admin cancelled your session")
    assert_equal 1, pushes.size
    assert_match(/\AGroup · /, pushes.first.dig("body", "en"))
  end

  test "removed coach is skipped" do
    @sara.update!(status: "removed")
    cancel(@admin, coach_leaving: true)
    assert_equal [ @owner.id ], recipients("CoachNa admin cancelled your session")
  end

  test "admin moves: flag + admin id, owner and coach pushed once each" do
    assert_difference -> { Notification.where(recipient_type: "client").count }, 1 do
      result = move(@admin)
      assert_equal true, result[:session][:rescheduledByAdmin]
    end
    @slot.reload
    assert_equal @admin.id, @slot.rescheduled_by
    assert @slot.rescheduled_by_admin
    assert_equal Time.utc(2030, 12, 16, 15), @slot.starts_at
    assert_equal [ @owner.id, @sara.id ].sort, recipients("CoachNa admin moved your session").sort
    assert_equal 2, pushes.size
  end

  test "admin changes coach: old and new coach keep their push, owner gets the admin one, nobody twice" do
    assert_difference -> { Notification.where(recipient_type: "client").count }, 1 do
      result = recoach(@admin, @omar)
      assert_equal true, result[:session][:coachChangedByAdmin]
    end
    @slot.reload
    assert_equal @omar.id, @slot.coach_id
    assert_equal @admin.id, @slot.coach_changed_by
    assert @slot.coach_changed_by_admin
    assert_equal [ @omar.id ], recipients("Session assigned to you")
    assert_equal [ @sara.id ], recipients("Session moved to another coach")
    assert_equal [ @owner.id ], recipients("CoachNa admin changed your session's coach")
    assert_equal 3, pushes.size
  end

  test "admin changes coach to the owner: owner is pushed once" do
    recoach(@admin, @owner)
    assert_equal [ @owner.id ], recipients("Session assigned to you")
    assert_empty recipients("CoachNa admin changed your session's coach")
    assert_equal 2, pushes.size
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
    assert pushes.none? { _1.dig("title", "en").to_s.start_with?("CoachNa admin") }
    assert_equal [ @sara.id, @sara.id, @sara.id ], pushes.map { _1.dig("recipient", "id") }.select { _1 == @sara.id }
  end
end
