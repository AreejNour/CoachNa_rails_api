# Phone codes go out through the `code` outbox queue: the Node worker's handleCode (coaches_api src/otp/code.worker.ts)
# opens the sealed code and sends it with the SMS_DRIVER provider. The server still makes the code (PhoneOtp), and nobody
# waits for the send (D11): a failed send is logged by the worker and recorded on the outbox row, never a 502 here.
# The payload is the one Node's queueCode writes (src/otp/code.queue.ts), with exactly these keys:
#   { v: 1, verificationId:, sealed:, lang:, ip: }
module CodeQueue
  LANGUAGES = %w[ar en].freeze
  DIRECT_SEND_WARNING = "[code-queue] CODE_QUEUE_KEY not set; sending the code directly".freeze

  # Writes the `code` row for a code just made, in the caller's transaction, and publishes it after the commit. The code
  # is sealed (CodeSeal), never stored in the clear; ip is the person's address (Akedly limits sends per person).
  # Returns the outbox id.
  # `ip`: the request's, read by a caller that queues after the answer (Current is reset by then).
  def self.enqueue!(verification_id:, code:, lang:, ip: Current.end_user_ip)
    payload = { v: 1, verificationId: verification_id, sealed: CodeSeal.seal(code), lang: language(lang), ip: ip }
    CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "code", payload: payload)
  end

  # Makes a code with `otp` (a PhoneOtp: hash, limits and expiry as always) and queues it, in one transaction: a failed
  # enqueue leaves no code row that would block a resend. Answers PhoneOtp#create's hash.
  # Without CODE_QUEUE_KEY outside production, today's direct send instead (see ready?).
  def self.issue!(otp, phone, lang)
    unless ready?
      created = otp.create(phone)
      CoachApp::OtpSender.deliver(phone, created[:code], lang)
      return created
    end

    ActiveRecord::Base.transaction do
      created = otp.create(phone)
      enqueue!(verification_id: created[:verification_id], code: created[:code], lang: lang)
      created
    end
  end

  # TEMPORARY (docs/temporary-code-to-remove.md, row 24): true when codes go through the queue. Outside production a dev
  # machine may have no CODE_QUEUE_KEY yet; then the callers keep the old direct send (CoachApp::OtpSender.deliver) and this
  # logs one warning per process. In production the key is required at boot (CodeSeal.validate_settings!), so this is
  # always true there. The same switch as Node's codeQueueReady().
  def self.ready?(production: Rails.env.production?)
    return true if production || CodeSeal.key_set?

    unless @warned
      @warned = true
      Rails.logger.warn(DIRECT_SEND_WARNING)
    end
    false
  end

  # "ar" or "en"; anything else is "ar", as every sender has always read it.
  def self.language(lang) = LANGUAGES.include?(lang.to_s) ? lang.to_s : "ar"
  private_class_method :language
end
