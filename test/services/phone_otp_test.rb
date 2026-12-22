require "test_helper"

class PhoneOtpTest < ActiveSupport::TestCase
  PHONE = "+201012345680"

  def reset_otp = PhoneOtp.new("coach_app", purpose: "reset_password")
  def signup_otp = PhoneOtp.new("coach_app")

  def assert_api_error(status, message)
    error = assert_raises(ApiError) { yield }
    assert_equal [ status, message ], [ error.status, error.message ]
  end

  test "create answers the code, its lifetime and the id of its row (Task 18)" do
    otp = signup_otp.create(PHONE)

    assert_equal %i[code expires_in_seconds verification_id], otp.keys.sort
    row = PhoneVerification.find(otp[:verification_id])
    assert_equal [ PHONE, Digest::SHA256.hexdigest(otp[:code]) ], [ row.phone, row.code_hash ]
  end

  test "rows carry the purpose, signup by default" do
    signup_otp.create(PHONE)
    reset_otp.create(PHONE)

    assert_equal %w[reset_password signup], PhoneVerification.where(phone: PHONE).pluck(:purpose).sort
  end

  test "a code of one purpose is refused by the other" do
    code = reset_otp.create(PHONE)[:code]

    assert_api_error(400, "otp expired") { signup_otp.verify_and_consume(PHONE, code) { flunk } }
    assert_api_error(400, "otp expired") { signup_otp.check_code(PHONE, code) }

    code = signup_otp.create(PHONE)[:code]
    assert_api_error(400, "invalid code") { reset_otp.check_code(PHONE, code) }
  end

  test "cooldown and hourly limits are counted per purpose" do
    signup_otp.create(PHONE)

    assert_nothing_raised { reset_otp.create(PHONE) }
    assert_api_error(429, "otp cooldown, try again shortly") { reset_otp.create(PHONE) }
  end

  test "a new code only consumes the open codes of its own purpose" do
    signup_otp.create(PHONE)
    reset_otp.create(PHONE)
    PhoneVerification.update_all(created_at: 10.minutes.ago)
    reset_otp.create(PHONE)

    assert_equal 1, PhoneVerification.where(phone: PHONE, purpose: "signup", consumed_at: nil).count
  end

  test "Arabic digits and spaces in a code are accepted" do
    code = reset_otp.create(PHONE)[:code]
    typed = " #{code[0, 3].tr("0123456789", "٠١٢٣٤٥٦٧٨٩")} #{code[3, 3]} "

    done = false
    reset_otp.verify_and_consume(PHONE, typed) { done = true }

    assert done
  end
end
