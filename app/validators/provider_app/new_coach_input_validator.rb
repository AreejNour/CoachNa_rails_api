module ProviderApp
  # A4: the request to add a coach from a session and put them on it: name, gender and phone, all required. The sport and the
  # branch are the session's.
  class NewCoachInputValidator
    Input = Data.define(:session_id, :name, :gender, :phone)

    def self.call!(session_id:, params:)
      name = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(params[:name].to_s, max: AcademyCoaches::NAME_MAX) }
      gender = params[:gender]
      CoachApp::Input.invalid!(:gender) unless CoachDetails::GENDERS.include?(gender)
      phone = CoachApp::Input.field(:phone) { CoachApp::Input.phone(params[:phone], params[:country]) }
      Input.new(session_id: session_id.to_s, name: name, gender: gender, phone: phone)
    end
  end
end
