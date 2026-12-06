module CoachApp
  class SettingsController < BaseController
    # The body's own keys are checked, so they must not be copied under a wrapper key.
    wrap_parameters false

    def notifications
      render_success(NotificationPrefs.call(current_coach))
    end

    def update_notifications
      render_success(NotificationPrefs.update!(current_coach, request.request_parameters))
    end
  end
end
