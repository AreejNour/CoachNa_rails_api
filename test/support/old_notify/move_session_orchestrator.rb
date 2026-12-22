# TEMPORARY (notification service, Task 11a; remove in Task 15): ProviderApp::MoveSessionOrchestrator as it was before the
# switch to Notify. Only `save` differs from today's: it tells people through the old SessionNoticeService and SessionChangeMapper
# (copied beside this file, Task 10). For the old-vs-new comparison only.
require_relative "session_notice_service"
require_relative "session_change_mapper"

module ProviderApp
  module OldNotify
    class MoveSessionOrchestrator < ProviderApp::MoveSessionOrchestrator
      private

      def save
        # Load
        context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, coach_id: @input.coach_id,
                                            branch_id: @input.branch_id, starts_at: @input.starts_at)
        change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

        # Decide
        MoveSessionRulesValidator.call!(change, @input)
        same_session!(change.session)
        settled = SubscriptionService.new(change).follow_move(SessionService.who_comes(change))
        moved = SessionService.move(change, settled.people, by: @by, note: @input.note)
        notices = OldNotify::SessionNoticeService.new(change, by: @by).moved(settled.people, note: @input.note)

        # Save
        SessionChangeWriter.save!(OldNotify::SessionChangeMapper.moved(change, moved, settled, notices, by: @by))

        now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
        Result.new(session: now.sessions.first, owner: now.owner, people: settled.people, notified: settled.people.map { _1.booking.client_id }.uniq.size)
      end
    end
  end
end
