module ProviderApp
  # Staff report a client's message, or a review about the place. The client is never told.
  class ReportsController < BaseController
    def create
      input = ReportInputValidator.call!(params)
      reported = ReportContext.load(provider_id: current_provider.id, user: current_gym_user, type: input.type, id: input.id)
      ReportRulesValidator.call!(reported)
      ReportWriter.save!(ReportMapper.call(input, reported, provider_id: current_provider.id, user_id: current_gym_user.id))
      render_success({}, status: :created)
    end
  end
end
