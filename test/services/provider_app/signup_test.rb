require "test_helper"

class ProviderApp::SignupTest < ActiveSupport::TestCase
  PHONE   = "+201012349991"
  COUNTRY = "EG"

  def request_otp_and_get_code(phone: PHONE, country: COUNTRY)
    result = ProviderApp::Signup.request_otp(phone: phone, country: country)
    result[:devCode]
  end

  def assert_api_error(status, message)
    error = assert_raises(ApiError) { yield }
    assert_equal [ status, message ], [ error.status, error.message ]
  end

  # Clean up providers/gym_users/branches/roles/phone_verifications created by each test
  teardown do
    PhoneVerification.where(phone: PHONE, account_type: "provider").delete_all
    if (gu = GymUser.find_by(phone: PHONE))
      prov = gu.provider
      Role.where(provider: prov).delete_all
      gu.user_branch_roles.delete_all
      gu.coach_branches.delete_all
      gu.delete
      Branch.where(provider: prov).delete_all
      prov.delete
    end
    ProviderRefreshToken.delete_all
  end

  # 1. Happy path: request_otp → verify with devCode, kind "academy"
  test "happy path creates provider, branch, owner gym_user, system roles, returns tokens" do
    dev_code = request_otp_and_get_code

    result = ProviderApp::Signup.verify(
      phone:    PHONE,
      country:  COUNTRY,
      code:     dev_code,
      password: "password123",
      name:     "Academy One",
      owner_name: "Owner One",
      email:    nil,
      kind:     "academy"
    )

    # Return shape
    assert result.key?(:provider)
    assert result.key?(:user)
    assert result.key?(:accessToken)
    assert result.key?(:refreshToken)

    # Provider kind
    provider = Provider.find(result[:provider][:id])
    assert_equal "academy", provider.kind

    # Default branch was created
    assert_equal 1, Branch.where(provider: provider).count

    # Owner GymUser
    gym_user = GymUser.find(result[:user][:id])
    assert gym_user.is_owner
    assert_equal PHONE, gym_user.phone

    # System roles created
    role_names = Role.where(provider: provider).pluck(:name).sort
    assert_equal [ "Manager", "Staff" ], role_names
  end

  # 2. Cross-type phone refused: a Coach with the same phone causes 409
  test "cross-type phone refused when Coach has same phone" do
    coach = Coach.create!(phone: "+201012349991", password_hash: "x", full_name: "Existing Coach")

    assert_api_error(409, "phone already registered") do
      ProviderApp::Signup.verify(
        phone:    PHONE,
        country:  COUNTRY,
        code:     "000000",
        password: "password123",
        name:     "My Gym",
        kind:     "trainer"
      )
    end
  ensure
    coach&.delete
  end

  # 3. Invalid kind refused with 400
  test "invalid kind raises ApiError 400" do
    dev_code = request_otp_and_get_code

    assert_api_error(400, "validation failed") do
      ProviderApp::Signup.verify(
        phone:    PHONE,
        country:  COUNTRY,
        code:     dev_code,
        password: "password123",
        name:     "Wizard Gym",
        kind:     "wizard"
      )
    end
  end

  def sign_up(name, kind: "trainer")
    ProviderApp::Signup.verify(phone: PHONE, country: COUNTRY, code: request_otp_and_get_code, password: "password123",
                               name: name, owner_name: "Owner One", kind: kind)
  end

  # Quick book link M2: a place made after migration 0137 gets its short name at sign-up (fill_link_slug).
  test "a private coach who signs up gets a link slug from the name" do
    result = sign_up("Hana Swim Qx")

    assert_equal "hana-swim-qx", Provider.find(result[:provider][:id]).link_slug
  end

  test "a name another place already holds gets the first 8 of the id after it" do
    Provider.create!(name: "Hana Swim Qx", kind: "trainer", status: "approved", link_slug: "hana-swim-qx")
    result = sign_up("Hana Swim Qx", kind: "academy")
    provider = Provider.find(result[:provider][:id])

    assert_equal "hana-swim-qx-#{provider.id.delete('-')[0, 8]}", provider.link_slug
  end

  test "a name with under 3 latin letters gets place- and the first 8 of the id" do
    result = sign_up("عمر سعيد")
    provider = Provider.find(result[:provider][:id])

    assert_equal "place-#{provider.id.delete('-')[0, 8]}", provider.link_slug
  end
end
