# TEMPORARY (notification service, Task 10; remove in Task 15): ProviderApp::CancelSessionOrchestrator as it was before the
# switch to Notify. Only `save` differs from today's: it tells people through the old SessionNoticeService and SessionChangeMapper
# (copied beside this file). For the old-vs-new comparison only.
require_relative "session_notice_service"
require_relative "session_change_mapper"

module ProviderApp
  module OldNotify
    class CancelSessionOrchestrator < ProviderApp::CancelSessionOrchestrator
      private

      def save
        # Load
        context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, cancelling: true)
        change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

        # Decide
        CancelSessionRulesValidator.call!(change, @input, by: @by)
        settled = SubscriptionService.new(change).give_back_all
        cancelled = SessionService.cancel(change, by: @by, reason: @input.reason, leaving: @input.leaving)
        notices = OldNotify::SessionNoticeService.new(change, by: @by).cancelled(settled.people, reason: @input.reason)

        # Save
        SessionChangeWriter.save!(OldNotify::SessionChangeMapper.cancelled(change, cancelled, settled, notices, by: @by))

        now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
        Result.new(session: now.sessions.first, owner: now.owner, notified: settled.people.map { _1.booking.client_id }.uniq.size)
      end
    end
  end
end
