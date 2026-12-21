# What one request knows, for code deep inside it (reset by Rails after each request).
class Current < ActiveSupport::CurrentAttributes
  # The person's address: a code service that limits sends per person needs it (OtpSender::Akedly).
  attribute :end_user_ip
end
