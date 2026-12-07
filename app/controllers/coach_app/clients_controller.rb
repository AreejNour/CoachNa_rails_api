module CoachApp
  class ClientsController < BaseController
    def index
      render_success(Clients.list(current_coach))
    end

    def show
      render_success(Clients.detail(current_coach, params[:id]))
    end

    def answer_photo
      download = Clients.answer_photo(current_coach, params[:id], params[:question_id])
      response.headers["Cache-Control"] = "no-store"
      if download[:url]
        redirect_to download[:url], allow_other_host: true
      else
        send_data download[:bytes], type: download[:mime], disposition: "inline"
      end
    end

    def meals
      render_success(ClientMeals.days(current_coach, params[:id], params[:from], params[:to]))
    end

    def meals_summary
      render_success(ClientMeals.summary(current_coach, params[:id], params[:days]))
    end

    def meal_photo
      download = ClientMeals.photo(current_coach, params[:id], params[:log_id], params[:index] || 0)
      response.headers["Cache-Control"] = "no-store"
      if download[:url]
        redirect_to download[:url], allow_other_host: true
      else
        send_data download[:bytes], type: download[:mime], disposition: "inline"
      end
    end

    def mark_seen
      Notifications.mark_seen(current_coach)
      render_success({})
    end
  end
end
