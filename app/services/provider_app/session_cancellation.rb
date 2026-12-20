module ProviderApp
  # Whether a session can be cancelled as it is, for the admin's form, and the words for what a client got back. Cancelling is
  # CancelSessionOrchestrator.
  module SessionCancellation
    MAX_REASON = 300

    # Whether someone holds the session, so that it has to be moved or given away instead.
    def self.new_time_required?(provider:, slot:, by:)
      return false if provider.kind == "gym" || (by.is_a?(AdminUser) && provider.status == "deactivated")

      ProviderApp::MoveClients.bookings(slot).exists?
    end

    def self.outcome_sentences(outcome)
      if outcome[:type] == "package"
        { ar: arabic_digits("عادت الحصة إلى باقتك: متبقٍ #{outcome[:left]} من #{outcome[:total]}."),
          en: "The session is back in your package: #{outcome[:left]} of #{outcome[:total]} left." }
      else
        egp = egp_text(outcome[:amount_piastres])
        { ar: arabic_digits("سنرد #{egp} جنيه إلى بطاقتك ونرسل لك رسالة عند الانتهاء."),
          en: "We'll refund EGP #{egp} to your card and email you when it's done." }
      end
    end

    def self.email_outcome(outcome)
      if outcome[:type] == "package"
        { type: "package", left: outcome[:left], total: outcome[:total] }
      else
        { type: "refund", amountPiastres: outcome[:amount_piastres] }
      end
    end

    # 25000 -> "250", 12550 -> "125.50".
    def self.egp_text(piastres)
      (piastres % 100).zero? ? (piastres / 100).to_s : Kernel.format("%.2f", piastres / 100.0)
    end

    # Western digits to Arabic-Indic; a decimal point between digits becomes the Arabic separator "٫".
    def self.arabic_digits(text)
      text.gsub(/(?<=\d)\.(?=\d)/, "٫").gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }
    end
  end
end
