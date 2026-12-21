module Admin
  # Edits a sport's names and icon. Its key never changes, so links to /admin/sports/<key> keep working.
  class EditSportOrchestrator
    # No sport has this key.
    NotFound = Class.new(StandardError)

    # `key`: from the URL. `form`: the edit form's fields, with `version` (the row's xmin when the page was read).
    # The cleaned input once saved; false when someone changed the sport since the page read it (nothing saved). Raises
    # SportInputValidator::Invalid or NotFound.
    def self.call(key, form, admin:)
      input = SportInputValidator.edit!(form)

      # Load
      sports = SportDocumentsContext.sports
      sport = sports.find { _1.key == key } || raise(NotFound)

      # Decide
      SportRulesValidator.edit!(sports, sport, input)
      columns = SportMapper.edited(input, admin_id: admin.id, now: Time.current)

      # Save
      saved = SportWriter.edit!(sport.id, input.version, columns)
      saved ? input : false
    end
  end
end
