module ProviderApp
  # Parses and validates the editable fields of a branch, reusing ProfileFieldParams
  # for the shared gender/description/location/working-hours validators.
  # `name` is required on create, optional on update.
  module BranchParams
    NAME_MAX = 100

    def self.parse(params, require_name:)
      attrs = {}

      if require_name || params.key?(:name)
        attrs[:name] = CoachApp::Input.trimmed(params[:name], max: NAME_MAX)
      end

      attrs[:gender_policy] = ProfileFieldParams.gender_policy(params[:genderPolicy]) if params.key?(:genderPolicy)
      attrs[:description]   = ProfileFieldParams.description(params[:description])    if params.key?(:description)
      if params.key?(:location)
        attrs[:latitude], attrs[:longitude] = ProfileFieldParams.location(params[:location])
      end
      if params.key?(:governorate) || params.key?(:area)
        attrs[:governorate], attrs[:area] = Areas.parse(params[:governorate], params[:area])
      end
      attrs[:working_hours] = ProfileFieldParams.working_hours(params[:workingHours]) if params.key?(:workingHours)

      if params.key?(:sessionMinutes)
        value = params[:sessionMinutes]
        CoachApp::Input.invalid! unless Branch::SESSION_MINUTES.include?(value)
        attrs[:session_minutes] = value
      end

      attrs
    end
  end
end
