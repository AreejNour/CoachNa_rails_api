require "openssl"
require "base64"

# The code seal: a sign-up or reset code travels in a `code` outbox row sealed, never in the clear (AES-256-GCM under
# CODE_QUEUE_KEY). The format is shared with the Node API (coaches_api src/otp/code-seal.ts): base64 of
# iv (12 bytes) + tag (16 bytes) + ciphertext. coaches_api src/otp/code-seal.fixture.json proves each side opens what the
# other sealed.
module CodeSeal
  class Error < StandardError; end

  IV_BYTES = 12
  TAG_BYTES = 16
  KEY_BYTES = 32
  MISSING_KEY_WARNING = "[code-seal] CODE_QUEUE_KEY is not set; phone codes are sent directly (not queued) until it is set".freeze

  def self.seal(code)
    cipher = OpenSSL::Cipher.new("aes-256-gcm").encrypt
    cipher.key = key!
    iv = cipher.random_iv
    ciphertext = cipher.update(code.to_s) + cipher.final
    Base64.strict_encode64(iv + cipher.auth_tag + ciphertext)
  end

  # Raises CodeSeal::Error when the value was changed, cut short, or sealed under another key.
  def self.open(sealed)
    bytes = Base64.strict_decode64(sealed.to_s)
    raise Error, "sealed code is too short" if bytes.bytesize <= IV_BYTES + TAG_BYTES

    cipher = OpenSSL::Cipher.new("aes-256-gcm").decrypt
    cipher.key = key!
    cipher.iv = bytes.byteslice(0, IV_BYTES)
    cipher.auth_tag = bytes.byteslice(IV_BYTES, TAG_BYTES)
    (cipher.update(bytes.byteslice(IV_BYTES + TAG_BYTES..)) + cipher.final).force_encoding(Encoding::UTF_8)
  rescue ArgumentError, OpenSSL::Cipher::CipherError => e
    raise Error, "sealed code does not open (#{e.class})"
  end

  # Run at boot. In production CODE_QUEUE_KEY is always required (production already refuses SMS_DRIVER=console:
  # CoachApp::OtpSender.validate_settings!); elsewhere a missing key only logs one warning and codes are sent directly
  # (seal and open raise when called), so a dev server and rake tasks still start. A key that is set must be 32 bytes of
  # base64 everywhere.
  def self.validate_settings!(production: Rails.env.production?)
    if setting("CODE_QUEUE_KEY").nil?
      raise "CODE_QUEUE_KEY is required in production (it seals the phone codes; the same value as in coaches_api)" if production

      Rails.logger.warn(MISSING_KEY_WARNING)
      warn MISSING_KEY_WARNING unless Rails.env.test?
      return
    end
    raise "CODE_QUEUE_KEY must be 32 bytes, base64 (e.g. `openssl rand -base64 32`)" if parse_key(setting("CODE_QUEUE_KEY")).nil?
  end

  # True when CODE_QUEUE_KEY is set to a usable key (CodeQueue.ready? decides with it).
  def self.key_set? = !parse_key(setting("CODE_QUEUE_KEY")).nil?

  def self.key!
    parse_key(setting("CODE_QUEUE_KEY")) ||
      raise(Error, "CODE_QUEUE_KEY is not set (or not 32 bytes of base64): phone codes cannot be sealed or opened")
  end
  private_class_method :key!

  def self.parse_key(text)
    key = Base64.strict_decode64(text.to_s)
    key.bytesize == KEY_BYTES ? key : nil
  rescue ArgumentError
    nil
  end
  private_class_method :parse_key

  def self.setting(name) = ENV[name].to_s.strip.presence
  private_class_method :setting
end
