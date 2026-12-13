module Admin
  # Turns the admin form's text fields into what ProviderApp::CoachDetails takes. Only the fields the form
  # sent are passed on; an emptied one clears the value.
  module CoachDetailsForm
    def self.given(form)
      given = {}
      given[:gender] = form[:gender].presence if form.key?(:gender)
      given[:experienceYears] = years(form[:experience_years]) if form.key?(:experience_years)
      given[:languages] = Array(form[:languages]).compact_blank if form.key?(:languages)
      given
    end

    # Not a whole number: passed as typed, so the rules refuse it.
    def self.years(text)
      return nil if text.blank?

      text.to_s.strip.match?(/\A\d{1,3}\z/) ? text.to_i : text
    end
    private_class_method :years
  end
end
