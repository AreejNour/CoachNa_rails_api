module ProviderApp
  # Staff side of the training chat: clients messaging an academy or private coach.
  # Routes are keyed by the client's id.
  class ChatsController < BaseController
    def index
      render_success(TrainingChat.list(current_gym_user, current_provider, q: params[:q]))
    end

    def messages
      render_success(TrainingChat.messages(current_gym_user, current_provider, params[:client_id], before: params[:before]))
    end

    def read
      render_success(TrainingChat.mark_read!(current_gym_user, current_provider, params[:client_id]))
    end

    def block = render_success(TrainingChat.block!(current_gym_user, current_provider, params[:client_id], blocked: true))

    def unblock = render_success(TrainingChat.block!(current_gym_user, current_provider, params[:client_id], blocked: false))

    def send_message
      args = [ current_gym_user, current_provider, params[:client_id] ]
      message, created =
        if params[:photo].present?
          TrainingChat.send_photo!(*args, params[:photo], client_ref: params[:clientRef])
        else
          TrainingChat.send_text!(*args, body: params[:body], client_ref: params[:clientRef])
        end
      render_success({ message: message }, status: created ? :created : :ok)
    end

    def photo
      download = TrainingChat.photo(current_gym_user, current_provider, params[:client_id], params[:message_id])
      response.headers["Cache-Control"] = "no-store"
      if download[:url]
        redirect_to download[:url], allow_other_host: true
      else
        send_data download[:bytes], type: download[:mime], disposition: "inline"
      end
    end
  end
end
