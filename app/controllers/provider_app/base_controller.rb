module ProviderApp
  # For routes that need a signed-in provider (gym user).
  class BaseController < ApplicationController
    before_action :require_provider!

    private

    attr_reader :current_gym_user, :current_provider

    def require_provider!
      header      = request.headers["Authorization"].to_s
      gym_user_id = AccessToken.verify(header.delete_prefix("Bearer ")) if header.start_with?("Bearer ")
      @current_gym_user = GymUser.find_by(id: gym_user_id) if gym_user_id
      @current_provider = current_gym_user&.provider
      # A removed member's access token stops working at once, not when it expires.
      raise ApiError.new(401, "unauthorized") unless current_gym_user&.status == "active"
    end

    # Returns true when the current gym user holds the given permission.
    # Pass `branch:` (a Branch record) for per-branch keys.
    def permitted?(key, branch: nil)
      Permissions.allows?(current_gym_user, key, branch_id: branch&.id)
    end

    # Raises ApiError 403 unless the current gym user holds the given permission.
    def authorize!(key, branch: nil)
      raise ApiError.new(403, "forbidden") unless permitted?(key, branch: branch)
    end
  end
end
