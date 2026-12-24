module ProviderApp
  # PUT /provider/sessions/:slot_id/reopen  C: the owner opens an empty session of an open weekly time again.
  class SessionReopensController < BaseController
    def update
      input = ReopenSessionInputValidator.call!(session_id: params[:slot_id])
      result = ReopenSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input)
      render_success({ session: SessionRowDto.call(result.session, result.owner) })
    end
  end
end
