# TEMPORARY (notification service, Task 14a; remove in Task 15): ProviderApp::AddSportFileOrchestrator as it was before the switch
# to Notify. Only `save` differs from today's: it tells the owner through the old CoachNoticeService and SportFileMapper (copied
# beside this file). For the old-vs-new comparison only.
require_relative "coach_notice_service"
require_relative "sport_file_mapper"

module ProviderApp
  module OldNotify
    class AddSportFileOrchestrator < ProviderApp::AddSportFileOrchestrator
      private

      def save
        # Load
        documents = CoachDocumentsDto.load([ @coach ]).for(@coach)
        owner = CoachDocumentsContext.owner(@coach.provider_id)

        # Decide
        SportFileRulesValidator.add!(documents, @document_id, @input)
        change = SportDocumentService.new(@coach, documents).add(@document_id, by_team: !@by_admin.nil?)
        notices = change.opened ? [ CoachNoticeService.new(@coach, owner: owner).sport_opened(change.opened) ] : []

        # Save
        @stored ||= store
        SportFileWriter.save!(SportFileMapper.call(@coach, change, notices, now: Time.current, by: @by_admin, stored: @stored))
      end
    end
  end
end
