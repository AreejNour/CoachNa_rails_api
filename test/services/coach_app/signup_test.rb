require "test_helper"

class CoachApp::SignupTest < ActiveSupport::TestCase
  PHONE   = "+201012349990"
  COUNTRY = "EG"

  teardown do
    PhoneVerification.where(phone: PHONE, account_type: "coach").delete_all
    Coach.where(phone: PHONE).delete_all
  end

  test "refuses signup when the phone already belongs to a provider (gym_user)" do
    e164     = "+201099888777"
    provider = Provider.create!(name: "Fit", kind: "trainer", status: "incomplete")
    GymUser.create!(provider: provider, name: "Owner", phone: e164,
                    password_hash: CoachApp::Password.digest("password1"),
                    is_owner: true, status: "active")
    error = assert_raises(ApiError) do
      CoachApp::Signup.request_otp(phone: "1099888777", country: "EG")
    end
    assert_equal 409, error.status
    assert_equal "phone already registered", error.message
  ensure
    GymUser.where(phone: e164).delete_all
    Provider.where(id: provider&.id).delete_all
  end
end
