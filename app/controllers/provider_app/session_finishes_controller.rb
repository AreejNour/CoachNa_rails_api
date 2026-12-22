module ProviderApp
  # POST /provider/sessions/:slot_id/finish  its coach or the owner marks a session that has started as finished; its clients
  #                                          are asked whether they came. An academy coach may call it for their own sessions.
  class SessionFinishesController < BaseController
    def create
      input = FinishSessionInputValidator.call!(session_id: params[:slot_id])
      result = FinishSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input)
      render_success(FinishSessionResponseDto.new(result).as_json)
    end
  end
end
