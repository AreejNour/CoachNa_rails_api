require "test_helper"

# A2 Task 2: the owner (and the admin) adds or edits a coach with or without coach-app access.
class ProviderApp::AcademyCoachesAccessTest < ActiveSupport::TestCase
  HASH = CoachApp::Password.digest("Demo@12345")
  Service = ProviderApp::AcademyCoaches
  PHONE = "+201011117001".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Acad", kind: "academy", status: "approved"), :swimming)
    @main = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201011117000", password_hash: HASH,
                             is_owner: true, status: "active")
  end

  def add(phone: PHONE, **opts)
    Service.add!(@academy, name: "Sara", phone: phone, sports: %w[swimming], details: { gender: "female" }, **opts)
  end

  def invites_for(coach)
    OutboxMessage.where(kind: "notify").select { _1.payload["type"] == "invite.coach" && _1.payload.dig("to", "id") == coach.id }
  end

  def assert_api_error(status, message = nil)
    error = assert_raises(ApiError) { yield }
    assert_equal status, error.status
    assert_equal message, error.message if message
  end

  test "added with access: invited, with the invite, as today" do
    coach = add
    assert_equal [ "invited", true, true ], [ coach.status, coach.app_access, coach.invite_sms_sent ]
    assert_equal 1, invites_for(coach).size
  end

  test "added without access: active, no invite, nothing said about an invite" do
    coach = add(app_access: false)
    assert_equal [ "active", false, nil ], [ coach.reload.status, coach.app_access, coach.invite_sms_sent ]
    assert_nil coach.password_hash
    assert_empty invites_for(coach)
  end

  test "an invited coach added again without access gets no new invite" do
    coach = add
    again = add(app_access: false)
    assert_equal coach.id, again.id
    assert_equal [ "active", false ], [ again.reload.status, again.app_access ]
    assert_equal 1, invites_for(coach).size
  end

  test "re-adding the phone of an active coach without access is today's 409" do
    add(app_access: false)
    assert_api_error(409, "phone already registered") { add }
  end

  test "switching a signed-in coach off ends their sign-ins and forgets their phones" do
    coach = add
    coach.update!(status: "active", password_hash: HASH)
    ProviderApp::RefreshTokens.issue(coach.id)
    DeviceToken.create!(owner_type: "provider", owner_id: coach.id, token: "ExponentPushToken[a2-off]", platform: "android", language: "ar")
    DeviceToken.create!(owner_type: "provider", owner_id: @owner.id, token: "ExponentPushToken[a2-owner]", platform: "android", language: "ar")

    Service.update!(@academy, coach, app_access: false)

    assert_equal [ "active", false ], [ coach.reload.status, coach.app_access ]
    assert_equal 0, ProviderRefreshToken.where(gym_user_id: coach.id).count
    assert_equal 0, DeviceToken.where(owner_type: "provider", owner_id: coach.id).count
    assert_equal 1, DeviceToken.where(owner_type: "provider", owner_id: @owner.id).count
  end

  test "switching on a coach with no password makes them invited and sends the invite" do
    coach = add(app_access: false)
    Service.update!(@academy, coach, app_access: true)
    assert_equal [ "invited", true ], [ coach.reload.status, coach.app_access ]
    assert_equal 1, invites_for(coach).size
  end

  test "switching on a coach who has a password just gives access back" do
    coach = add
    coach.update!(status: "active", password_hash: HASH)
    Service.update!(@academy, coach, app_access: false)
    Service.update!(@academy, coach, app_access: true)
    assert_equal [ "active", true ], [ coach.reload.status, coach.app_access ]
    assert_equal 1, invites_for(coach).size
  end

  test "an invited coach switched off stays invited and gets no second invite" do
    coach = add
    Service.update!(@academy, coach, app_access: false)
    assert_equal [ "invited", false ], [ coach.reload.status, coach.app_access ]
    assert_equal 1, invites_for(coach).size
  end

  test "the owner's access can't be switched off" do
    assert_api_error(400) { Service.update!(@academy, @owner, app_access: false) }
    assert @owner.reload.app_access
  end

  test "app access must be true or false" do
    coach = add
    assert_api_error(400) { Service.update!(@academy, coach, app_access: "no") }
    assert_api_error(400) { add(phone: "+201011117002", app_access: "no") }
  end
end
