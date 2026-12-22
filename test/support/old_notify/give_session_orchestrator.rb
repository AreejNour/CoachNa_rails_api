# TEMPORARY (notification service, Task 11a; remove in Task 15): ProviderApp::GiveSessionOrchestrator as it was before the
# switch to Notify. Only `save` differs from today's: it tells people through the old SessionNoticeService and SessionChangeMapper
# (copied beside this file, Task 10). For the old-vs-new comparison only.
require_relative "session_notice_service"
require_relative "session_change_mapper"

module ProviderApp
  module OldNotify
    class GiveSessionOrchestrator < ProviderApp::GiveSessionOrchestrator
      private

      def save
        # Load
        context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, coach_id: @input.coach_id)
        change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

        # Decide
        GiveSessionRulesValidator.call!(change, starts_at: @starts_at)
        @starts_at ||= change.session.starts_at # also when we read again
        given = SessionService.give(change, by: @by, note: @input.note)
        notices = OldNotify::SessionNoticeService.new(change, by: @by).given(note: @input.note)

        # Save
        SessionChangeWriter.save!(OldNotify::SessionChangeMapper.call(change, given, notices))

        now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
        Result.new(session: now.sessions.first, owner: now.owner, notified: change.people.size)
      end
    end
  end
end
