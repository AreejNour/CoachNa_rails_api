require "support/give_session"

# Marking a session as finished as the route does, for any test: Sara's football group, started an hour ago.
module FinishSession
  include GiveSession

  def make_started
    make_given
    @slot.update!(starts_at: 1.hour.ago, ends_at: Time.current)
  end

  def finish_session(provider, slot, by:)
    input = ProviderApp::FinishSessionInputValidator.call!(session_id: slot.id)
    ProviderApp::FinishSessionOrchestrator.call(provider: provider, by: by, input: input)
  end

  def finish(by: @sara, slot: @slot) = finish_session(@academy, slot, by: by)

  # The questions sent to clients ("How was your session?").
  def asked = Notification.where(type: "session_finished")
end
