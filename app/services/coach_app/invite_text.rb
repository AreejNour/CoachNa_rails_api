module CoachApp
  # The text of the two invites, in Arabic and English, ending with the coach app's download links.
  # SMS and the console driver send or log it as is; on WhatsApp the same words are the approved
  # template, filled with the provider name and the two links.
  module InviteText
    KINDS = %i[coach_invite owner_ready].freeze

    # Starts and ends with fixed words: Meta rejects a template that starts or ends with a variable.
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
