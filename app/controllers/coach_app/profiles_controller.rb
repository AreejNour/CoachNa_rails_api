module CoachApp
  class ProfilesController < BaseController
    def update
      attributes = ProfileParams.parse(params)
      if current_coach.status == "approved"
        # The name is identity: once approved, only the team changes it.
        if attributes.key?(:full_name) && attributes[:full_name] != current_coach.full_name
          raise ApiError.new(409, "name_change_needs_team")
        end
      elsif !Coach::EDITABLE_STATUSES.include?(current_coach.status)
        raise ApiError.new(409, "profile not editable in current state")
      end

      current_coach.with_lock do
        if attributes.key?(:email) && attributes[:email] != current_coach.email
          EmailChange.check!(current_coach, attributes[:email], params[:currentPassword])
        end
        current_coach.update!(attributes)
      end
      render_success({ coach: CoachJson.call(current_coach) })
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "email already registered")
    end
  end
end
