module ProviderApp
  # Parses and validates the editable fields of a branch, reusing ProfileFieldParams
  # for the shared gender/description/location/working-hours validators.
  # `name` is required on create, optional on update.
  module BranchParams
    NAME_MAX = 100
    ADDRESS_MAX = 120
    DIRECTIONS_MAX = 280
    BRING_MAX = 500
    POOL_NOTE_MAX = 120
    # What a swimming branch's pool can have; the apps and the Node API use the same keys.
    # Covered and women only belong to each weekly time instead (D1, PlaceFacts).
    POOL_FEATURES = %w[heated children m25 m50 changing_rooms showers step_free].freeze
    ADDRESS_FIELDS = %i[street building floor landmark].freeze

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
      ADDRESS_FIELDS.each do |field|
        attrs[field] = CoachApp::Input.field(field) { optional_text(params[field], max: ADDRESS_MAX) } if params.key?(field)
      end
      attrs[:directions] = CoachApp::Input.field(:directions) { optional_text(params[:directions], max: DIRECTIONS_MAX) } if params.key?(:directions)
      attrs[:what_to_bring] = CoachApp::Input.field(:what_to_bring) { optional_text(params[:whatToBring], max: BRING_MAX) } if params.key?(:whatToBring)
      attrs[:pool_features] = CoachApp::Input.field(:pool_features) { pool_features(params[:poolFeatures]) } if params.key?(:poolFeatures)
      attrs[:pool_note] = CoachApp::Input.field(:pool_note) { optional_text(params[:poolNote], max: POOL_NOTE_MAX) } if params.key?(:poolNote)
      attrs[:working_hours] = ProfileFieldParams.working_hours(params[:workingHours], clearable: kind != "gym") if params.key?(:workingHours)

      if params.key?(:sessionMinutes)
        value = params[:sessionMinutes]
        CoachApp::Input.invalid!(:session_minutes) unless Branch::SESSION_MINUTES.include?(value)
        attrs[:session_minutes] = value
      end

      attrs
    end

    def self.pool_features(value)
      CoachApp::Input.invalid! unless value.is_a?(Array) && (value - POOL_FEATURES).empty?
      POOL_FEATURES & value
    end
    private_class_method :pool_features

    # Trimmed text, or nil when the value is null or blank (that clears the field).
    def self.optional_text(value, max:)
      return nil if value.nil? || (value.is_a?(String) && value.valid_encoding? && value.strip.empty?)

      CoachApp::Input.trimmed(value, max: max)
    end
    private_class_method :optional_text
  end
end
