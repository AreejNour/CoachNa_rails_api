# TEMPORARY (notification service, Task 14a; remove in Task 15): Admin::DecideSportFileOrchestrator as it was before the switch to
# Notify. Only `save` and `notice` differ from today's: they tell the owner through the old CoachNoticeService and SportFileMapper
# (copied beside this file). For the old-vs-new comparison only.
require_relative "coach_notice_service"
require_relative "sport_file_mapper"

module Admin
  module OldNotify
    class DecideSportFileOrchestrator < Admin::DecideSportFileOrchestrator
      private

      def save(reason)
        # Load
        documents = ProviderApp::CoachDocumentsDto.load([ @coach ]).for(@coach)
        owner = ProviderApp::CoachDocumentsContext.owner(@coach.provider_id)

        # Decide
        file = SportFileDecisionValidator.call!(@coach, documents, file_id: @file_id, version: @version, decision: @decision)
        service = ProviderApp::SportDocumentService.new(@coach, documents)
        change = @decision == :approve ? service.approve(file) : service.reject(file, reason)
        notice = notice(ProviderApp::OldNotify::CoachNoticeService.new(@coach, owner: owner), change)

        # Save
        ProviderApp::SportFileWriter.save!(ProviderApp::OldNotify::SportFileMapper.call(@coach, change, [ notice ].compact, now: Time.current, by: @admin))
        change.document
      end

      def notice(service, change)
        return unless @coach.approval_status == "approved"

        if @decision == :reject then service.file_rejected(change.document, change.reason)
        elsif change.opened then service.sport_opened(change.opened)
        end
      end
    end
  end
end
