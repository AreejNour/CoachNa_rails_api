module Admin
  # The reason or note an admin writes when deciding on a coach, provider or document. It is emailed
  # and shown in the app, so it is cleaned (null bytes out, Windows line breaks as one character) and capped.
  module ReasonText
    MAX = 500

    def self.clean(text)
      CoachApp::Input.clean_text(text.to_s).strip
    end

    def self.too_long?(text) = text.length > MAX

    TOO_LONG = "Keep it to #{MAX} characters or fewer.".freeze
  end
end
