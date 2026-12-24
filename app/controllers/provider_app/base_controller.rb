module ProviderApp
  # For routes that need a signed-in provider (gym user).
  class BaseController < ApplicationController
    before_action :require_provider!
    before_action :limit_coach_access!

    # What an academy coach (a member who isn't the owner) may call: read their own profile and
    # schedule, and mark their own sessions as finished. Everything else is the owner's. Gyms keep their role-based staff permissions.
    COACH_ALLOWED = { "me" => %w[show update_email update_password destroy deletion], "availability_rules" => %w[index], "slots" => %w[index create preview private_clients],
                      "branches" => %w[index], "home_banners" => %w[index],
                      "booked_sessions" => %w[index history show],
                      # Their one action on a session: marking their own as finished (the rules validator checks it is theirs).
                      "session_finishes" => %w[create],
                      "replacements" => %w[index accept decline withdraw],
                      "chats" => %w[index messages send_message photo read block unblock], "reports" => %w[create], "devices" => %w[create destroy],
                      "notifications" => %w[index read read_all unread_count],
                      "sport_list" => %w[index] }.freeze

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
      # A coach whose app access the owner switched off is signed out on their next request (A2).
      raise ApiError.new(401, "unauthorized") unless current_gym_user.app_access?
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
      ProviderApp::ScheduleRules.require_assigned!(current_provider, coach_id, branch_id)
    end
  end
end
