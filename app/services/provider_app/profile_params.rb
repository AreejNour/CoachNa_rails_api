module ProviderApp
  # The profile fields a provider (trainer/gym) may change.
  # Only these keys are ever read; status, commission and the like can't be set through this route.
  # Note: working_hours is validated here but ignored by the trainer profiles controller (M2).
  module ProfileParams
    DESCRIPTION_MAX = ProfileFieldParams::DESCRIPTION_MAX
    GENDER_POLICIES = ProfileFieldParams::GENDER_POLICIES
    WEEKDAYS        = ProfileFieldParams::WEEKDAYS
    TIME            = ProfileFieldParams::TIME

    def self.parse(params, kind: "gym")
      attrs = {}
      attrs[:gender_policy] = ProfileFieldParams.gender_policy(params[:genderPolicy]) if params.key?(:genderPolicy)
      attrs[:description]   = ProfileFieldParams.description(params[:description])    if params.key?(:description)
      if params.key?(:location)
        attrs[:latitude], attrs[:longitude] = ProfileFieldParams.location(params[:location], clearable: kind != "gym")
      end
      attrs[:working_hours] = ProfileFieldParams.working_hours(params[:workingHours]) if params.key?(:workingHours)
      CoachApp::Input.invalid! if attrs.empty?
      attrs
    end
  end
end
