module CoachApp
  # The coach's support tickets (the same endpoints and shapes as Node's /client/support).
  class SupportController < BaseController
    def index
      render_success(Support.list(current_coach))
    end

    def create
      render_success(Support.create!(current_coach, params), status: :created)
    end

    def show
      render_success(Support.show(current_coach, params[:id]))
    end

    def reply
      render_success(Support.reply!(current_coach, params[:id], params), status: :created)
    end

    def close
      render_success(Support.close!(current_coach, params[:id]))
    end

    def photo
      download = Support.photo(current_coach, params[:id], params[:message_id], params[:index])
      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      if download[:url]
        redirect_to download[:url], allow_other_host: true
      else
        send_data download[:bytes], type: download[:mime] || "application/octet-stream", disposition: "inline"
      end
    end
  end
end
