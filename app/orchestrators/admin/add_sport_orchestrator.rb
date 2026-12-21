module Admin
  # Adds a sport with its documents: hidden, and last in the list.
  class AddSportOrchestrator
    # `form`: the add form's fields. The new Sport, or SportInputValidator::Invalid.
    def self.call(form, admin:)
      input = SportInputValidator.call!(form)

      # Load
      sports = SportDocumentsContext.sports

      # Decide
      SportRulesValidator.call!(sports, input)
      rows = SportMapper.new_rows(input, admin_id: admin.id, now: Time.current)

      # Save
      SportWriter.add!(rows)
    rescue SportWriter::Taken
      raise SportInputValidator::Invalid, SportRulesValidator.taken_message(input.name_en)
    end
  end
end
