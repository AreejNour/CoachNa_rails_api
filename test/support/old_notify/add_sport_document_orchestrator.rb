# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
require_relative "coach_notice_service"
require_relative "owner_notice_mapper"

module Admin
  module OldNotify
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
        notices = owners.map { ProviderApp::OldNotify::CoachNoticeService.document_added(_1, row, input.sport) }

        # Save
        SportDocumentWriter.add!(row, ProviderApp::OldNotify::OwnerNoticeMapper.call(notices, now: now))
        Result.new(row: row, told: owners.size)
      end
    end
  end
end
