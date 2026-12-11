module ProviderApp
  # The WhatsApp message (or SMS, per SMS_DRIVER) telling the owner of an account the team created (still "invited", no password) to activate
  # it in the coach app. Sent after the account is committed; a failed send never undoes anything, and
  # the admin can resend from the provider page. Returns true when the text went out.
  module OwnerInvite
    def self.deliver(provider)
      owner = provider.owner
      return false unless owner && owner.status == "invited"

      CoachApp::OtpSender.deliver_invite(owner.phone, kind: :owner_ready, provider_name: provider.name)
      true
    rescue ApiError => error
      Rails.logger.warn("[owner_invite] invite failed for provider #{provider.id}: #{error.message}")
      false
    end
  end
end
