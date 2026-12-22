# TEMPORARY (notification service, Task 11b; remove in Task 15): a coach's "yes" to a client's request as it was before the switch
# to Notify: ReplacementService#notice built the client's push, ReplacementWriter#messages wrote it with its in-app row, and the
# old way (Replacement.answer) told people with the old ReplacementNotify. Everything else is today's code. For the old-vs-new
# comparison only.
require_relative "replacement"

module ProviderApp
  module OldNotify
    class ReplacementService < ProviderApp::ReplacementService
      private

      # The client hears it, with the branch of the session they now go to.
      def notice(branch_name)
        handler = session["coach_id"] ? @l.coach&.fetch(:name) : @l.owner_name
        facts = { who: handler.to_s.split.first.presence || @l.provider[:name], first: @l.client[:name].to_s.split.first.to_s,
                  place: branch_name ? " · #{branch_name}" : "", move: move?, old: OldNotify::ReplacementNotify.times(time(session["starts_at"])),
                  new: OldNotify::ReplacementNotify.times(starts_at) }
        { recipient: { type: "client", id: request["client_id"] }, **OldNotify::ReplacementNotify.to_client("accepted", facts), data: { screen: "training_bookings" } }
      end
    end

    class ReplacementWriter < ProviderApp::ReplacementWriter
      def self.save!(plan, by:) = new(plan, by).save!

      private

      # The client's in-app row and its push, as CoachApp::Outbox.push! writes them.
      def messages
        notice = @plan.notice
        row = { id: SecureRandom.uuid, recipient_type: "client", recipient_id: notice[:recipient][:id], type: "session_replacement_accepted",
                title: notice[:title][:ar], title_en: notice[:title][:en], body: notice[:body][:ar], body_en: notice[:body][:en], data: notice[:data], created_at: now }
        push = { id: SecureRandom.uuid, kind: "push", payload: notice.merge(notificationId: row[:id]).deep_stringify_keys, created_at: now }
        { notifications: [ row ], messages: [ push ] }
      end
    end

    class AcceptReplacementOrchestrator < ProviderApp::AcceptReplacementOrchestrator
      private

      def accept
        # Load
        now = Time.current
        loaded = ReplacementContext.load(provider_id: @provider.id, request_id: @id)

        # Decide
        ReplacementRulesValidator.call!(loaded, @gym_user)
        service = OldNotify::ReplacementService.new(loaded, now: now, by: @gym_user)
        return OldNotify::Replacement.answer(provider: @provider, gym_user: @gym_user, id: @id, action: "accept", now: now) unless service.acceptable_now?

        plan = service.accept

        # Save
        OldNotify::ReplacementWriter.save!(plan, by: @gym_user)
        { status: "accepted", slot: Replacement.new_slot_json(@provider, plan.new_booking[:id]) }
      end
    end
  end
end
