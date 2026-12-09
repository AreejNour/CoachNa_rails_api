require "test_helper"

class ProviderApp::OtpTest < ActiveSupport::TestCase
  PHONE = "+201012345679"

  def assert_api_error(status, message)
    error = assert_raises(ApiError) { yield }
    assert_equal [ status, message ], [ error.status, error.message ]
  end

  test "create stores the code under the provider account type" do
    ProviderApp::Otp.create(PHONE)

    assert_equal [ "provider" ], PhoneVerification.where(phone: PHONE).pluck(:account_type)
  end

  test "a provider code does not verify a coach phone" do
    code = ProviderApp::Otp.create(PHONE)[:code]

    assert_api_error(400, "otp expired") { CoachApp::Otp.verify_and_consume(PHONE, code) { :ok } }
    assert_equal :ok, ProviderApp::Otp.verify_and_consume(PHONE, code) { :ok }
  end

  test "a coach code does not verify a provider phone" do
    code = CoachApp::Otp.create(PHONE)[:code]

    assert_api_error(400, "otp expired") { ProviderApp::Otp.check_code(PHONE, code) }
  end
end
