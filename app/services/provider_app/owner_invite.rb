module ProviderApp
  # The SMS telling the owner of an account the team created (still "invited", no password) to activate
  # it in the coach app. Sent after the account is committed; a failed send never undoes anything, and
  # the admin can resend from the provider page. Returns true when the text went out.
  module OwnerInvite
    def self.deliver(provider)
      owner = provider.owner
      return false unless owner && owner.status == "invited"

      CoachApp::OtpSender.deliver_text(owner.phone, text(provider))
      true
    rescue ApiError => error
      Rails.logger.warn("[owner_invite] invite SMS failed for provider #{provider.id}: #{error.message}")
      false
    end

    def self.text(provider)
      "حساب #{provider.name} على CoachNa جاهز. ثبّت تطبيق CoachNa للمدربين، ثم اضغط \"تفعيل حسابي\" واستخدم رقم هاتفك هذا.\n" \
        "Your CoachNa account for #{provider.name} is ready. Install the CoachNa coach app, then tap \"Activate my account\" and use this phone number."
    end
  end
end
