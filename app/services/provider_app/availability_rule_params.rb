module ProviderApp
  # Parses and validates an availability rule. Branch & coach must belong to the provider.
  module AvailabilityRuleParams
    TIME = ProfileFieldParams::TIME
    NOTE_MAX = 280

    def self.parse(params, provider:)
      branch = provider.branches.find_by(id: params[:branchId]) || raise(ApiError.new(404, "branch not found"))

      coach = nil
      if (coach_id = params[:coachId].presence)
        # Only someone who coaches here (removed members and a non-coaching owner can't take sessions).
        coach = provider.gym_users.coaching.find_by(id: coach_id)
        raise ApiError.new(404, "coach not found") unless coach
      end

      kind = params[:kind]
      CoachApp::Input.invalid! unless AvailabilityRule::KINDS.include?(kind)

      weekday = params[:weekday]
      CoachApp::Input.invalid! unless weekday.is_a?(Integer) && weekday.between?(0, 6)

      start_time = params[:startTime]
      end_time   = params[:endTime]
      CoachApp::Input.invalid! unless start_time.is_a?(String) && start_time.match?(TIME)
      CoachApp::Input.invalid! unless end_time.is_a?(String) && end_time.match?(TIME)
      CoachApp::Input.invalid! unless start_time < end_time

      audience = params[:audience].nil? ? "mixed" : params[:audience]
      CoachApp::Input.invalid! unless AvailabilityRule::AUDIENCES.include?(audience)

      capacity = params[:capacity]
      if kind == "group"
        CoachApp::Input.invalid! unless capacity.is_a?(Integer) && capacity >= 1
      else
        CoachApp::Input.invalid! unless capacity.nil?
      end

      attrs = {
        branch_id:  branch.id,
        coach_id:   coach&.id,
        kind:       kind,
        weekday:    weekday,
        start_time: start_time,
        end_time:   end_time,
        capacity:   capacity,
        audience:   audience
      }

      attrs[:note] = note(params[:note]) if params.key?(:note)
      attrs[:published] = !!params[:published] if params.key?(:published)

      attrs
    end

    def self.note(raw)
      return nil if raw.nil?
      CoachApp::Input.invalid! unless raw.is_a?(String)
      trimmed = raw.strip
      return nil if trimmed.empty?
      CoachApp::Input.invalid! if trimmed.length > NOTE_MAX
      trimmed
    end
    private_class_method :note
  end
end
