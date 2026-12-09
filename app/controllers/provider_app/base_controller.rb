module ProviderApp
  # For routes that need a signed-in provider (gym user).
  class BaseController < ApplicationController
    before_action :require_provider!
    before_action :limit_coach_access!

    # What an academy coach (a member who isn't the owner) may call: read their own profile and
    # schedule. Everything else is the owner's. Gyms keep their role-based staff permissions.
    COACH_ALLOWED = { "me" => %w[show], "availability_rules" => %w[index], "slots" => %w[index],
                      "booked_sessions" => %w[index] }.freeze

    private

    attr_reader :current_gym_user, :current_provider

    def limit_coach_access!
      return unless academy_coach?
      return if COACH_ALLOWED.fetch(controller_name, []).include?(action_name)

      raise ApiError.new(403, "forbidden")
    end

    def academy_coach?
      current_provider.kind == "academy" && !current_gym_user.is_owner
    end

    # Rows an academy coach may see: only their own (the owner sees all).
    def own_rows(scope)
      academy_coach? ? scope.where(coach_id: current_gym_user.id) : scope
    end

    def require_provider!
      header      = request.headers["Authorization"].to_s
      gym_user_id = AccessToken.verify(header.delete_prefix("Bearer ")) if header.start_with?("Bearer ")
      @current_gym_user = GymUser.find_by(id: gym_user_id) if gym_user_id
      @current_provider = current_gym_user&.provider
      # A removed member's access token stops working at once, not when it expires.
      raise ApiError.new(401, "unauthorized") unless current_gym_user&.status == "active"
      # A coach of an academy that's been suspended/rejected/deactivated is signed out now (401, so the
      # app clears the session rather than treating it as being offline).
      raise ApiError.new(401, "unauthorized") if current_gym_user.academy_blocked?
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

    # Academies only: a coach (nil = the owner) may only get slots at branches they are assigned to.
    def require_assigned!(coach_id, branch_id)
      return unless current_provider.kind == "academy"

      member = coach_id && current_provider.gym_users.find_by(id: coach_id)
      return if ProviderApp::CoachBranches.assigned?(member, branch_id, provider: current_provider)

      raise ApiError.new(409, "coach not at this branch")
    end
  end
end
