module ProviderApp
  # The signed-in person's own notifications; an academy coach has theirs.
  class NotificationsController < BaseController
    def index
      filters = { about: params[:about], unread: params[:unread], coach_id: params[:coachId], from: params[:from], to: params[:to], q: params[:q] }
      render_success(Notifications.list(current_gym_user, filters: filters, lang: params[:lang], before: params[:before]))
    end

    def read
      render_success({ notification: Notifications.mark_read!(current_gym_user, params[:id], lang: params[:lang]) })
    end

    def read_all
      render_success(Notifications.mark_all_read!(current_gym_user))
    end

    def unread_count
      render_success({ count: Notifications.unread_count(current_gym_user) })
    end
  end
end
