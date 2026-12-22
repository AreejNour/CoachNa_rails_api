# Phone codes, one instance per account type ("coach", "provider") and purpose ("signup" by default).
# Same table, settings and messages as the Node API's OTP service, which keeps client codes in the
# same table under account_type 'client'. Codes are scoped by account type and purpose, so a code for
# one kind of account or use can never verify another.
class PhoneOtp
  def initialize(account_type, purpose: "signup")
    @account_type = account_type
    @purpose = purpose
  end

  def create(phone)
    enforce_limits(phone)
    scope(phone).where(consumed_at: nil).update_all(consumed_at: Time.current)

    code = generate_code
    row = PhoneVerification.create!(
      phone: phone, account_type: @account_type, purpose: @purpose, code_hash: digest(code),
      expires_at: ttl_seconds.seconds.from_now
    )
    # verification_id: the row a queued code names (CodeQueue), so the worker sends it only while it is still open.
    { code: code, expires_in_seconds: ttl_seconds, verification_id: row.id }
  end

  # Checks a code without using it, so the person can fill in their details next.
  def check_code(phone, code)
    with_valid_code(phone, code) { |_row| nil }
  end

  # Yields only for the right code. The code is consumed in the block's transaction, so it stays
  # usable if the block fails.
  def verify_and_consume(phone, code)
    with_valid_code(phone, code) do |row|
      row.update!(consumed_at: Time.current)
      yield
    end
  end

  private

  # A wrong code raises after the commit, because raising inside would roll back the attempt
  # it just counted.
  def with_valid_code(phone, code)
    code = CoachApp::PhoneNumber.ascii_digits(code.to_s).gsub(/\s+/, "")
    failure = reported = nil
    result = PhoneVerification.transaction do
      row = scope(phone).where(consumed_at: nil).where("expires_at > ?", Time.current)
        .order(created_at: :desc).lock.first
      # Akedly must hear every code typed for one it delivered, right or wrong (after the commit: nothing waits holding the row).
      reported = row.provider_ref if row&.provider_ref && row.attempts < max_attempts
      failure = check(row, code)
      next if failure

      yield row
    end
    raise ApiError.new(400, failure) if failure

    result
  ensure
    CoachApp::OtpSender::Akedly.report(reported, code) if reported
  end

  def check(row, code)
    return "otp expired" unless row
    return "too many attempts" if row.attempts >= max_attempts
    return if ActiveSupport::SecurityUtils.secure_compare(row.code_hash, digest(code))

    row.update!(attempts: row.attempts + 1)
    row.attempts >= max_attempts ? "too many attempts" : "invalid code"
  end

  def enforce_limits(phone)
    recent = scope(phone).where(created_at: 1.hour.ago..)
    newest = recent.maximum(:created_at)
    if newest && newest > cooldown_seconds.seconds.ago
      raise ApiError.new(429, "otp cooldown, try again shortly")
    end
    raise ApiError.new(429, "too many otp requests, try again later") if recent.count >= max_per_hour
  end

  def scope(phone) = PhoneVerification.where(phone: phone, account_type: @account_type, purpose: @purpose)

  def digest(code) = Digest::SHA256.hexdigest(code)

  def generate_code
    length = ENV.fetch("OTP_LENGTH", 6).to_i
    SecureRandom.random_number(10**length).to_s.rjust(length, "0")
  end

  def ttl_seconds = ENV.fetch("OTP_TTL_SECONDS", 300).to_i

  def max_attempts = ENV.fetch("OTP_MAX_ATTEMPTS", 5).to_i

  def cooldown_seconds = ENV.fetch("OTP_RESEND_COOLDOWN_SECONDS", 60).to_i

  def max_per_hour = ENV.fetch("OTP_MAX_PER_HOUR", 5).to_i
end
