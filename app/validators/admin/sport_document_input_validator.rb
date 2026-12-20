module Admin
  # The form of a sport document. Raises Invalid with what to write on the form.
  class SportDocumentInputValidator
    Invalid = Class.new(StandardError)
    # Who can be asked in the form. Private coaches and academies follow, each with its own pages.
    SENDERS = %w[academy_coach].freeze
    Input = Data.define(:sport, :name_en, :name_ar, :from_academy_coach, :show_to_clients)

    # `sport`: nil when editing, where only the names and senders count.
    def self.call!(params, sport:)
      raise Invalid, "Choose a sport." unless sport.nil? || ProviderApp::Sports::KEYS.include?(sport)

      names = %i[name_en name_ar].to_h { |key| [ key, CoachApp::Input.clean_text(params[key].to_s).squish ] }
      raise Invalid, "Write the name in English and in Arabic." if names.values.any?(&:empty?)
      raise Invalid, "Keep each name to #{SportDocument::NAME_MAX} characters or fewer." if names.values.any? { _1.length > SportDocument::NAME_MAX }

      senders = Array(params[:from]).map(&:to_s) & SENDERS
      raise Invalid, "Choose who sends it." if senders.empty?

      Input.new(sport: sport, **names, from_academy_coach: senders.include?("academy_coach"), show_to_clients: params[:show_to_clients] == "1")
    end
  end
end
