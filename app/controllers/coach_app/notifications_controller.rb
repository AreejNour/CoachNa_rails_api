module CoachApp
  class NotificationsController < BaseController
    def index
      render_success(Notifications.list(current_coach, lang: params[:lang], before: params[:before]))
    end

    def read
      render_success({ notification: Notifications.mark_read!(current_coach, params[:id], lang: params[:lang]) })
    end

    def read_all
      render_success(Notifications.mark_all_read!(current_coach))
    end

    def unread_count
      render_success({ count: Notifications.unread_count(current_coach) })
    end
  end
end
