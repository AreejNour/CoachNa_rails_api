module Admin
  # Adds a document to a sport, and tells every academy owner who has to send it now.
  class AddSportDocumentOrchestrator
    # `input`: from SportDocumentInputValidator.
    def self.call(input)
      now = Time.current

      # Load
      documents = SportDocumentsContext.documents
      owners = SportDocumentsContext.owners_to_tell(input.sport)

      # Decide
      SportDocumentRulesValidator.call!(documents.select { _1.sport == input.sport }, input, sport: input.sport)
      row = SportDocumentMapper.added(input, now: now)
      notices = owners.map { ProviderApp::CoachNoticeService.document_added(_1, row) }

      # Save
      SportDocumentWriter.add!(row, ProviderApp::OwnerNoticeMapper.call(notices, now: now))
      row
    end
  end
end
