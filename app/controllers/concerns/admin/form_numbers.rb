module Admin
  # Number conversions shared by the admin forms. Unparseable input is passed through as text so
  # the validation behind the form rejects it.
  module FormNumbers
    private

    # "250" / "250.5" (EGP) -> piastres integer; text unchanged when it is not a sane amount.
    def egp_to_piastres(text)
      value = BigDecimal(text.to_s.strip)
      return text.to_s unless value.finite? && value.abs <= 1_000_000

      (value * 100).round.to_i
    rescue ArgumentError, TypeError, FloatDomainError
      text.to_s
    end

    def integer(text)
      Integer(text.to_s.strip, 10)
    rescue ArgumentError
      text.to_s
    end

    # Piastres -> "250" or "250.50" for a form field.
    def piastres_to_egp(piastres)
      (piastres % 100).zero? ? (piastres / 100).to_s : format("%.2f", piastres / 100.0)
    end
  end
end
