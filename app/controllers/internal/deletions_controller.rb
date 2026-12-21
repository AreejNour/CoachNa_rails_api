module Internal
  # Called by the Node worker once an hour with the shared INTERNAL_JOBS_KEY. Without the key set, or with a wrong one, it isn't
  # there (404), so nobody outside learns it exists.
  class DeletionsController < ApplicationController
    before_action :require_key

    def finish
      result = ProviderApp::FinishDeletionsOrchestrator.call
      render_success({ deleted: result.deleted, waiting: result.waiting, failed: result.failed })
    end

    private

    def require_key
      key = ENV["INTERNAL_JOBS_KEY"].to_s
      sent = request.headers["X-Internal-Key"].to_s
      route_not_found unless key.length >= 32 && ActiveSupport::SecurityUtils.secure_compare(key, sent)
    end
  end
end
