module ProviderApp
  # PATCH /provider/cancel-rules { freeHours:, lateSwitch:, lateReturns: }: the academy owner or the private
  # coach sets the cancellation rules of new bookings. An academy's other coaches can't (BaseController).
  class CancelRulesController < BaseController
    # JSON wrapping would nest the body under "cancel_rule"; the keys are read from the top level.
    wrap_parameters false

    def update
      raise ApiError.new(403, "cancellation rules not available") unless %w[trainer academy].include?(current_provider.kind)

      authorize!("packages.manage")
      current_provider.update!(ProviderApp::CancelRules.parse(params))
      render_success({ cancelRules: ProviderApp::CancelRules.json(current_provider) })
    end
  end
end
