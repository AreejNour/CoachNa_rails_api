module ProviderApp
  module DocumentParams
    ALLOWED_CONTENT_TYPES = %w[image/jpeg image/png application/pdf].freeze
    MAX_BYTE_SIZE = 10 * 1024 * 1024

    def self.parse(params, file:)
      kind = params[:kind]
      CoachApp::Input.invalid! unless Document::KINDS.include?(kind)

      if kind == "certification"
        name   = CoachApp::Input.trimmed(params[:name].to_s,   max: 120)
        issuer = CoachApp::Input.trimmed(params[:issuer].to_s, max: 120)
      else
        # id_front / id_back / commercial_registration: name and issuer must be absent or blank
        CoachApp::Input.invalid! if params[:name].present?
        CoachApp::Input.invalid! if params[:issuer].present?
        name   = nil
        issuer = nil
      end

      CoachApp::Input.invalid! unless file
      CoachApp::Input.invalid! unless ALLOWED_CONTENT_TYPES.include?(file.content_type)
      CoachApp::Input.invalid! unless file.size <= MAX_BYTE_SIZE

      { kind: kind, name: name, issuer: issuer }
    end
  end
end
