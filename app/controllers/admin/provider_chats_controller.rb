module Admin
  # Read-only view of chats between clients and academies or private coaches. The only write is the view log:
  # each open of `show` records who opened the chat and when, as the other Chats page does.
  class ProviderChatsController < BaseController
    VIEWERS_SHOWN = 20

    def index
      @page = Admin::TrainingChatsContext.load(page: [ params[:page].to_i, 1 ].max)
    end

    def show
      @conversation = Conversation.training.includes(:client, :provider).find(params[:id])
      @messages = @conversation.messages.order(:sent_at, :id).to_a
      AdminChatView.create!(admin_id: current_admin.id, conversation_id: @conversation.id)
      @views = AdminChatView.includes(:admin_user).where(conversation_id: @conversation.id)
                            .order(viewed_at: :desc, id: :desc).limit(VIEWERS_SHOWN)
    end

    # Streams one photo message. The message must belong to the chat in the URL.
    def photo
      message = Conversation.training.find(params[:id]).messages.find(params[:message_id])
      return head :not_found unless message.photo?

      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      url = Storage.current.download_url(message.attachment_key, 300)
      return redirect_to(url, allow_other_host: true) if url

      mime = message.attachment_mime.to_s.downcase
      inline = Admin::ChatsController::INLINE_MIMES.include?(mime)
      send_data Storage.current.read(message.attachment_key), type: inline ? mime : "application/octet-stream",
                                                              disposition: inline ? "inline" : "attachment"
    rescue ActiveRecord::RecordNotFound, Storage::NotFound, Storage::InvalidKey
      head :not_found
    end
  end
end
