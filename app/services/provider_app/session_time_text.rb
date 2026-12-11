module ProviderApp
  # Cairo wall-clock text for notifications.
  module SessionTimeText
    AR_DAYS = %w[الأحد الاثنين الثلاثاء الأربعاء الخميس الجمعة السبت].freeze
    AR_MONTHS = %w[يناير فبراير مارس أبريل مايو يونيو يوليو أغسطس سبتمبر أكتوبر نوفمبر ديسمبر].freeze
    AR_DIGITS = "٠١٢٣٤٥٦٧٨٩".chars.freeze

    # «الأحد ١٣ ديسمبر، ٥:٠٠ م» / "Sun 13 Dec, 5:00 PM".
    def self.format(time, language)
      t = time.in_time_zone(ProviderApp::ScheduleTime::ZONE)
      hour12 = t.hour % 12 == 0 ? 12 : t.hour % 12
      clock = Kernel.format("%d:%02d", hour12, t.min)
      if language == :ar
        text = "#{AR_DAYS[t.wday]} #{t.day} #{AR_MONTHS[t.month - 1]}، #{clock} #{t.hour < 12 ? 'ص' : 'م'}"
        text.gsub(/\d/) { AR_DIGITS[_1.to_i] }
      else
        "#{t.strftime('%a')} #{t.day} #{t.strftime('%b')}, #{clock} #{t.hour < 12 ? 'AM' : 'PM'}"
      end
    end
  end
end
