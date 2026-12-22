# The `code` outbox rows a test queued (CodeQueue), opened: what the Node worker's handleCode would send.
module QueuedCodes
  # One hash per `code` row for this phone's codes, oldest first: phone, the opened code, lang, ip, the payload's keys,
  # the code row's id and the outbox row.
  def queued_codes(phone)
    verifications = PhoneVerification.where(phone: phone).index_by(&:id)
    OutboxMessage.where(kind: "code").order(:created_at).filter_map do |row|
      payload = row.payload
      verification = verifications[payload["verificationId"]]
      next unless verification

      { phone: verification.phone, code: CodeSeal.open(payload["sealed"]), lang: payload["lang"], ip: payload["ip"],
        keys: payload.keys.sort, verification_id: verification.id, row: row }
    end
  end

  # [ phone, code, lang ] for each queued code: what the old tests read from the stubbed direct sender.
  def queued_sends(phone) = queued_codes(phone).map { [ _1[:phone], _1[:code], _1[:lang] ] }

  # The dev fallback: no CODE_QUEUE_KEY (outside production) for the block, the one warning not yet given.
  def without_code_queue_key
    saved = ENV["CODE_QUEUE_KEY"]
    ENV["CODE_QUEUE_KEY"] = nil
    CodeQueue.instance_variable_set(:@warned, false)
    yield
  ensure
    ENV["CODE_QUEUE_KEY"] = saved
    CodeQueue.instance_variable_set(:@warned, false)
  end

  # Records the direct sends (CoachApp::OtpSender.deliver) the block makes: [ phone, code, lang ] each.
  def direct_sends
    sent = []
    swap_method(CoachApp::OtpSender, :deliver, ->(phone, code, lang = nil) { sent << [ phone, code, lang ] }) { yield }
    sent
  end

  # The log lines the block writes.
  def logged
    lines = StringIO.new
    saved = Rails.logger
    Rails.logger = Logger.new(lines)
    yield
    lines.string
  ensure
    Rails.logger = saved
  end
end
