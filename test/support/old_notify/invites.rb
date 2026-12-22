# TEMPORARY (notification service, Task 19; remove in Task 15): the coach and owner invites as they were before Task 19,
# sent directly from Rails (CoachApp::OtpSender.deliver_invite) instead of queued as notify invite.coach / invite.owner.
# Copied unchanged from CoachApp::OtpSender.deliver_invite (with its INVITE_TEMPLATES), CoachApp::InviteText,
# ProviderApp::AcademyCoaches#send_invite and ProviderApp::OwnerInvite.deliver, for the invites comparison
# (test/notify/invites_compare_test.rb).
module OldNotify
  module Invites
    INVITE_TEMPLATES = {
      coach_invite: "TWILIO_WHATSAPP_INVITE_COACH_SID",
      owner_ready: "TWILIO_WHATSAPP_INVITE_OWNER_SID"
    }.freeze
    META_TEMPLATES = { coach_invite: "coachna_coach_invite", owner_ready: "coachna_owner_ready" }.freeze

    # Was CoachApp::OtpSender.deliver_invite.
    def self.deliver_invite(phone, kind:, provider_name:)
      kind = kind.to_sym
      raise ArgumentError, "unknown invite kind #{kind.inspect}" unless INVITE_TEMPLATES.key?(kind)

      case driver
      when "whatsapp"
        CoachApp::OtpSender::WhatsApp.post_template(phone, ENV.fetch(INVITE_TEMPLATES[kind]), {
          # Meta refuses variables with line breaks, tabs or long runs of spaces.
          "1" => provider_name.to_s.squish, "2" => InviteText.link("COACH_APP_IOS_URL"), "3" => InviteText.link("COACH_APP_ANDROID_URL")
        })
      when "meta"
        CoachApp::OtpSender::Meta.post_template(phone, META_TEMPLATES.fetch(kind), "ar",
                                                [ provider_name.to_s.squish, InviteText.link("COACH_APP_IOS_URL"), InviteText.link("COACH_APP_ANDROID_URL") ])
      else Rails.logger.info("[invite] #{kind} for #{phone}: #{InviteText.body(kind, provider_name)}")
      end
    end

    def self.driver = (ENV["SMS_DRIVER"].to_s.strip.presence || "console").downcase

    # Was ProviderApp::AcademyCoaches#send_invite.
    def self.send_coach_invite(provider, coach)
      deliver_invite(coach.phone, kind: :coach_invite, provider_name: provider.name)
      coach.invite_sms_sent = true
    rescue ApiError => error
      Rails.logger.warn("[academy_coaches] invite failed for coach #{coach.id}: #{error.message}")
      coach.invite_sms_sent = false
    end

    # Was ProviderApp::OwnerInvite.deliver.
    def self.owner_invite(provider)
      owner = provider.owner
      return false unless owner && owner.status == "invited"

      deliver_invite(owner.phone, kind: :owner_ready, provider_name: provider.name)
      true
    rescue ApiError => error
      Rails.logger.warn("[owner_invite] invite failed for provider #{provider.id}: #{error.message}")
      false
    end

    # Was CoachApp::InviteText.
    module InviteText
      def self.body(kind, provider_name)
        "مرحبًا، #{lines(kind.to_sym, provider_name)}\n" \
          "iPhone: #{link("COACH_APP_IOS_URL")}\nAndroid: #{link("COACH_APP_ANDROID_URL")}\n" \
          "نراك قريبًا! See you soon!"
      end

      def self.link(name) = ENV[name].to_s.strip

      def self.lines(kind, name)
        case kind
        when :coach_invite
          "#{name} دعاك للانضمام كمدرب على تمارينو. ثبّت تطبيق تمارينو للمدربين، ثم اضغط \"تفعيل حسابي\" واستخدم رقم هاتفك هذا.\n" \
            "#{name} invited you to coach on Tamareeno. Install the Tamareeno Coach app, then tap \"Activate my account\" and use this phone number."
        when :owner_ready
          "حساب #{name} على تمارينو جاهز. ثبّت تطبيق تمارينو للمدربين، ثم اضغط \"تفعيل حسابي\" واستخدم رقم هاتفك هذا.\n" \
            "Your Tamareeno account for #{name} is ready. Install the Tamareeno Coach app, then tap \"Activate my account\" and use this phone number."
        else
          raise ArgumentError, "unknown invite kind #{kind.inspect}"
        end
      end
      private_class_method :lines
    end
  end
end
