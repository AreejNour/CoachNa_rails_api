module Admin
  # No two documents of a sport share a name, in either language. The database holds it too, for two clicks at once.
  class SportDocumentRulesValidator
    # `others`: the sport's documents now, without the one being edited. `sport`: a Sport.
    def self.call!(others, input, sport:)
      taken = others.any? { _1.name_en.downcase == input.name_en.downcase || _1.name_ar.downcase == input.name_ar.downcase }
      raise SportDocumentInputValidator::Invalid, taken_message(sport) if taken
    end

    def self.taken_message(sport) = "#{sport.name_en} already has a document with this name."
  end
end
