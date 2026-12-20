module ProviderApp
  class ReportMapper
    def self.call(input, reported, provider_id:, user_id:, now: Time.current)
      { id: SecureRandom.uuid, target_type: input.type, target_id: reported.id, reporter_type: "staff", reporter_id: user_id, provider_id: provider_id,
        client_id: reported.client_id, reason: input.reason, details: input.details, status: "open", created_at: now }
    end
  end
end
