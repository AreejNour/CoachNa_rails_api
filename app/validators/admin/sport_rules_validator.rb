module Admin
  # A sport's key and names are its own: no other sport has them, ignoring case. Runs no query.
  class SportRulesValidator
    # `sports`: every sport now. `input`: from SportInputValidator.
    def self.call!(sports, input)
      english = sports.find { _1.key == input.key || same?(_1.name_en, input.name_en) }
      raise SportInputValidator::Invalid, taken_message(english.name_en) if english

      arabic = sports.find { same?(_1.name_ar, input.name_ar) }
      raise SportInputValidator::Invalid, arabic_taken_message(arabic.name_en) if arabic
    end

    # An edit: the names only (the key never changes), against every sport but `sport` itself.
    def self.edit!(sports, sport, input)
      others = sports.reject { _1.id == sport.id }
      english = others.find { same?(_1.name_en, input.name_en) }
      raise SportInputValidator::Invalid, taken_message(english.name_en) if english

      arabic = others.find { same?(_1.name_ar, input.name_ar) }
      raise SportInputValidator::Invalid, arabic_taken_message(arabic.name_en) if arabic
    end

    def self.taken_message(name) = "A sport called #{name} already exists."

    def self.arabic_taken_message(name) = "Another sport (#{name}) already uses this Arabic name."

    def self.same?(a, b) = a.downcase == b.downcase
    private_class_method :same?
  end
end
