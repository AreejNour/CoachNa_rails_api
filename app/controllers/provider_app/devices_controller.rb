module ProviderApp
  # Push tokens of the signed-in provider account (owner or academy coach), stored as owner_type
  # "provider" with the gym user id. Same shape as CoachApp::DevicesController.
  class DevicesController < BaseController
    PLATFORMS = %w[ios android].freeze
    LANGUAGES = %w[ar en].freeze

    def create
      token = CoachApp::Input.trimmed(params[:token], max: 512)
      platform = params[:platform]
      language = params[:language]
      CoachApp::Input.invalid! unless PLATFORMS.include?(platform) && LANGUAGES.include?(language)

      DeviceToken.upsert(
        { owner_type: "provider", owner_id: current_gym_user.id, token: token, platform: platform, language: language,
          last_seen_at: Time.current },
        unique_by: :token
      )
      render_success({})
    end

    def destroy
      DeviceToken.where(token: params[:token].to_s.strip, owner_type: "provider", owner_id: current_gym_user.id).delete_all
      render_success({})
    end
  end
end
