module Admin
  # The admin list searches. Names ignore Arabic letter variants (أإآٱ -> ا, ى -> ي, ة -> ه) and
  # tashkeel; phones match however they were typed (01012345678, 010 1234 5678, +20..., Arabic digits)
  # against the stored +20... form; LIKE characters (\ % _) in the text match literally.
  module Search
    LETTERS_FROM = "أإآٱىة".freeze
    LETTERS_TO = "اااايه".freeze
    # Tashkeel (064B-065F, 0670) and tatweel (0640).
    MARKS = "\\u064B-\\u065F\\u0670\\u0640".freeze

    # The text with letter variants unified and marks removed.
    def self.fold(text)
      text.to_s.tr(LETTERS_FROM, LETTERS_TO).gsub(/[\u064B-\u065F\u0670\u0640]/, "")
    end

    # The digits to look for inside a stored phone, or nil when the text isn't a phone number.
    # A leading 0 or 00 or + is the dialling part, which the stored +20... form spells differently.
    def self.phone_digits(text)
      typed = CoachApp::PhoneNumber.ascii_digits(text.to_s).strip.delete(" -().\u00A0")
      return nil unless typed.match?(/\A\+?\d+\z/)

      digits = typed.delete("+")
      typed.start_with?("+") ? digits : digits.sub(/\A0+/, "")
    end

    # [sql, binds] for `where`: any of the +names+ columns (folded), +phones+ columns or +plain+ columns match.
    def self.condition(text, names: [], phones: [], plain: [])
      q = text.to_s.strip
      binds = { like: like(q), folded: like(fold(q)) }
      parts = names.map { |column| "#{folded_sql(column)} ILIKE :folded" }
      parts += plain.map { |column| "#{column} ILIKE :like" }
      if (digits = phone_digits(q)).present?
        binds[:phone] = like(digits)
        parts += phones.map { |column| "#{column} ILIKE :phone" }
      end
      [ parts.join(" OR "), binds ]
    end

    def self.like(text)
      "%#{ActiveRecord::Base.sanitize_sql_like(text)}%"
    end

    def self.folded_sql(column)
      "regexp_replace(translate(#{column}, '#{LETTERS_FROM}', '#{LETTERS_TO}'), '[#{MARKS}]', '', 'g')"
    end
  end
end
