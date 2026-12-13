module Admin
  # Number conversions shared by the admin forms. Unparseable input is passed through as text so
  # the validation behind the form rejects it.
  module FormNumbers
    private

    # "250" / "250.5" / "٢٥٠٫٥" (EGP) -> piastres integer; text unchanged when it is not a sane amount.
    # The wide guard only keeps the number inside the column; the form's own rules set the real maximum.
    def egp_to_piastres(text)
      Admin::Numbers.piastres(text, max_egp: 10_000_000) || text.to_s
    rescue Admin::Numbers::TooLarge
      Admin::Numbers::TOO_BIG
    rescue ArgumentError
      text.to_s
    end

    def integer(text)
      plain = Admin::Numbers.plain(text)
      Integer(plain.to_s.delete(","), 10)
    rescue ArgumentError
      text.to_s
    end

    # Piastres -> "250" or "250.50" for a form field.
    def piastres_to_egp(piastres)
      (piastres % 100).zero? ? (piastres / 100).to_s : format("%.2f", piastres / 100.0)
    end
  end
end
