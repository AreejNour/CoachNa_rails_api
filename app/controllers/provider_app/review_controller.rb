module ProviderApp
  class ReviewController < BaseController
    def status
      render_success({
        status:            current_provider.status,
        missing:           ProviderApp::ReviewStatus.missing(current_provider),
        # What still keeps clients from finding them, once approved.
        goLive:            current_provider.kind == "gym" ? nil : Admin::ProviderGoLive.missing(current_provider),
        details:           ProviderApp::ReviewDetails.call(current_provider),
        rejectionReason:   current_provider.rejection_reason,
        commissionPercent: current_provider.commission_percent&.to_f
      })
    end

    def submit
      unless Provider::EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "profile not submittable in current state")
      end

      gaps = ProviderApp::ReviewStatus.missing(current_provider)
      raise ApiError.new(400, "missing requirements", missing: gaps) if gaps.any?

      current_provider.with_lock do
        current_provider.update!(
          status:               "pending_review",
          profile_submitted_at: Time.current,
          rejection_reason:     nil
        )
      end

      render_success({ status: "pending_review" })
    end
  end
end
