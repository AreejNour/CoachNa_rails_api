module ProviderApp
  # Parses and validates the editable fields of a branch, reusing ProfileFieldParams
  # for the shared gender/description/location/working-hours validators.
  # `name` is required on create, optional on update.
  module BranchParams
    NAME_MAX = 100

    # A provider can't have two active branches with the same name (trimmed, any letter case).
    # Gyms are left as they were. +name+ is the branch's name to check; +except+ the branch being edited.
    def self.check_unique_name!(provider, name, except: nil)
      return if provider.kind == "gym" || name.blank?

      taken = provider.branches.active.where.not(id: except&.id).where("lower(btrim(name)) = ?", name.strip.downcase).exists?
      return unless taken

      error = ApiError.new(409, "branch name already used")
      error.field = :duplicate_name
      raise error
    end

    def self.parse(params, require_name:, kind: "gym")
      attrs = {}

      if require_name || params.key?(:name)
        attrs[:name] = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(params[:name], max: NAME_MAX) }
      end

      attrs[:gender_policy] = ProfileFieldParams.gender_policy(params[:genderPolicy]) if params.key?(:genderPolicy)
      attrs[:description]   = CoachApp::Input.field(:description) { ProfileFieldParams.description(params[:description]) } if params.key?(:description)
      if params.key?(:location)
        attrs[:latitude], attrs[:longitude] = ProfileFieldParams.location(params[:location], clearable: kind != "gym")
      end
      if params.key?(:governorate) || params.key?(:area)
        attrs[:governorate], attrs[:area] = CoachApp::Input.field(:area) { Areas.parse(params[:governorate], params[:area]) }
      end
      attrs[:working_hours] = ProfileFieldParams.working_hours(params[:workingHours]) if params.key?(:workingHours)

      if params.key?(:sessionMinutes)
        value = params[:sessionMinutes]
        CoachApp::Input.invalid!(:session_minutes) unless Branch::SESSION_MINUTES.include?(value)
        attrs[:session_minutes] = value
      end

      attrs
    end
  end
end
