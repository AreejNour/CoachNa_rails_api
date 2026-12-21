module Admin
  # Adds a document to a sport, and tells the owner of every academy with that sport in its list.
  class AddSportDocumentOrchestrator
    # `input`: from SportDocumentInputValidator, with its Sport.
    Result = Data.define(:row, :told)

    def self.call(input)
      now = Time.current

      # Load
      documents = SportDocumentsContext.documents
      owners = SportDocumentsContext.owners_to_tell(input.sport.id)

      # Decide
      SportDocumentRulesValidator.call!(documents.select { _1.sport_id == input.sport.id }, input, sport: input.sport)
      row = SportDocumentMapper.added(input, now: now)
      notices = owners.map { ProviderApp::CoachNoticeService.document_added(_1, row, input.sport) }

      # Save
      SportDocumentWriter.add!(row, ProviderApp::OwnerNoticeMapper.call(notices, now: now))
      Result.new(row: row, told: owners.size)
    end
  end
end
