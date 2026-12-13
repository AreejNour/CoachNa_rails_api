module Admin
  # Typed numbers from admin forms. Accepts Arabic-Indic and Persian digits, the Arabic decimal point
  # (٫) and thousands mark (٬). A comma followed by exactly three digits (repeatable) is a thousands
  # separator; a single comma followed by one or two digits is a decimal point; any other comma is refused.
  module Numbers
    # Typed number is well formed but too big for the column; callers pass it on so the form's own limit refuses it.
    class TooLarge < ArgumentError; end
    TOO_BIG = 10**12

    ARABIC_DIGITS = CoachApp::PhoneNumber::ARABIC_DIGITS
    ASCII_DIGITS = CoachApp::PhoneNumber::ASCII_DIGITS
    THOUSANDS = /\A\d{1,3}(,\d{3})+(\.\d*)?\z/
    COMMA_DECIMAL = /\A\d*,\d{1,2}\z/

    # "١٢٠٠٫٥" -> "1200.5". "" stays "". nil when the text can't be a plain number.
    def self.plain(text)
      value = text.to_s.strip.tr(ARABIC_DIGITS, ASCII_DIGITS).delete("\u066C").tr("\u066B", ".")
      return value if value.empty? || !value.include?(",")
      return value.delete(",") if value.match?(THOUSANDS)
      return value.tr(",", ".") if value.match?(COMMA_DECIMAL)

      nil
    end

    # Money typed in EGP -> piastres (Integer), at most two decimals. nil for blank. ArgumentError otherwise.
    def self.piastres(text, max_egp: 1_000_000)
      value = plain(text)
      return nil if value == ""
      raise ArgumentError, "not an amount" unless value&.match?(/\A\d{1,15}(\.\d{1,2})?\z/)

      piastres = (BigDecimal(value) * 100).to_i
      raise TooLarge, "too large" if piastres > max_egp * 100

      piastres
    end

    # A percentage from 0 to 100 with at most two decimals, as a BigDecimal. ArgumentError otherwise.
    def self.percent(text)
      value = plain(text)
      raise ArgumentError, "not a percentage" unless value&.match?(/\A\d{1,3}(\.\d{1,2})?\z/)

      number = BigDecimal(value)
      raise ArgumentError, "out of range" unless number.between?(0, 100)

      number
    end
  end
end
