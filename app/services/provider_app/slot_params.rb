module ProviderApp
  # Parses and validates a one-off session slot. Branch & coach must belong to the provider.
  module SlotParams
    KINDS = %w[private group].freeze
    CAPACITY_MAX = 1000

    def self.parse(params, provider:)
      branch = provider.branches.find_by(id: params[:branchId]) || raise(ApiError.new(404, "branch not found"))

      coach = nil
      # At an academy the owner's own session carries the owner's id (A4: no coach there means the academy will choose).
      # A private coach's stays without one.
      if (coach_id = params[:coachId].presence)
        # Only someone who coaches here (removed members and a non-coaching owner can't take sessions).
        coach = provider.gym_users.coaching.find_by(id: coach_id)
        raise ApiError.new(404, "coach not found") unless coach
      elsif provider.kind == "academy"
        coach = provider.gym_users.owner.current.first
      end

      kind = params[:kind]
      CoachApp::Input.invalid! unless KINDS.include?(kind)

      starts_at_raw = params[:startsAt]
      ends_at_raw   = params[:endsAt]
      CoachApp::Input.invalid! unless starts_at_raw.is_a?(String) && ends_at_raw.is_a?(String)

      begin
        starts_at = ProviderApp::ScheduleTime::ZONE.parse(starts_at_raw)
        ends_at   = ProviderApp::ScheduleTime::ZONE.parse(ends_at_raw)
      rescue ArgumentError, TypeError
        CoachApp::Input.invalid!
      end
      CoachApp::Input.invalid! if starts_at.nil? || ends_at.nil?
      CoachApp::Input.invalid! unless starts_at < ends_at

      audience = params[:audience].nil? ? ProviderApp::ProviderAudience.default_for(provider) : params[:audience]
      CoachApp::Input.invalid! unless SessionSlot::AUDIENCES.include?(audience)

      capacity = params[:capacity]
      if kind == "group"
        CoachApp::Input.invalid! unless capacity.is_a?(Integer) && capacity.between?(1, CAPACITY_MAX)
      else
        capacity = 1 if capacity.nil?
        CoachApp::Input.invalid! unless capacity == 1
      end

      {
        branch_id:  branch.id,
        coach_id:   coach&.id,
        kind:       kind,
        starts_at:  starts_at,
        ends_at:    ends_at,
        capacity:   capacity,
        audience:   audience,
        sport_id:   SessionSport.parse(params[:sport]), # settled by SessionCreate, once the coach is known
        # D1: women-only pool, covered pool (nothing while the database lacks the columns)
        **PlaceFacts.row(PlaceFacts.read!(params[:wholePlace], params[:covered], audience: audience, sport_key: params[:sport].presence))
      }
    end
  end
end
