module Admin
  # Read-only view of patient-coach conversations. The only write is the view log: each page
  # load of `show` records who opened the chat and when.
  class ChatsController < BaseController
    # Only these are served inline; the stored mime is user-controlled, so anything else is a download.
    INLINE_MIMES = %w[image/jpeg image/png image/webp image/gif].freeze
    PER_PAGE = 50
    PREVIEW_LENGTH = 80
    VIEWERS_SHOWN = 20

    def index
      @q = params[:q]
      @status = params[:status].presence_in(Admin::SubscriptionsController::STATUSES)
      scope = Conversation.nutrition.joins(subscription: %i[client coach])
                          .where("EXISTS (SELECT 1 FROM messages WHERE messages.conversation_id = conversations.id)")
      scope = scope.where(subscriptions: { status: @status }) if @status
      scope = scope.merge(search_scope(@q)) if @q.present?

      @total = scope.count
      @total_pages = [ (@total / PER_PAGE.to_f).ceil, 1 ].max
      @page = params[:page].to_i.clamp(1, @total_pages)
      @conversations = scope.includes(subscription: %i[client coach coach_package])
                            .order(Arel.sql("conversations.last_message_at DESC NULLS LAST, conversations.id"))
                            .limit(PER_PAGE).offset((@page - 1) * PER_PAGE).to_a
      load_summaries(@conversations.map(&:id))
    end

    def show
      @conversation = Conversation.nutrition.includes(subscription: %i[client coach coach_package]).find(params[:id])
      @subscription = @conversation.subscription
      @messages = @conversation.messages.order(:sent_at, :id).to_a
      # One view per page load; "Viewed by" below then includes this open.
      AdminChatView.create!(admin_id: current_admin.id, conversation_id: @conversation.id)
      @views = AdminChatView.includes(:admin_user).where(conversation_id: @conversation.id)
                            .order(viewed_at: :desc, id: :desc).limit(VIEWERS_SHOWN)
    end

    # Streams one photo message. The message must belong to the conversation in the URL.
    def photo
      message = Conversation.nutrition.find(params[:id]).messages.find(params[:message_id])
      return head :not_found unless message.photo?

      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      url = Storage.current.download_url(message.attachment_key, 300)
      if url
        redirect_to url, allow_other_host: true
      else
        mime = message.attachment_mime.to_s.downcase
        if INLINE_MIMES.include?(mime)
          send_data Storage.current.read(message.attachment_key), type: mime, disposition: "inline"
        else
          send_data Storage.current.read(message.attachment_key), type: "application/octet-stream",
                                                                  disposition: "attachment"
        end
      end
    rescue ActiveRecord::RecordNotFound, Storage::NotFound, Storage::InvalidKey
      head :not_found
    end

    private

    # Free-text lookup across the patient's and the coach's name or phone (ILIKE, wildcards escaped).
    def search_scope(q)
      like = "%#{ActiveRecord::Base.sanitize_sql_like(q)}%"
      Conversation.nutrition.where(
        "clients.full_name ILIKE :like OR clients.phone ILIKE :like OR " \
        "coaches.full_name ILIKE :like OR coaches.phone ILIKE :like", like: like
      )
    end

    # @counts: conversation_id => message count; @last_messages: conversation_id => newest message.
    def load_summaries(ids)
      @counts = Message.where(conversation_id: ids).group(:conversation_id).count
      @last_messages = Message.where(conversation_id: ids)
                              .select("DISTINCT ON (conversation_id) *")
                              .order(:conversation_id, sent_at: :desc, id: :desc)
                              .index_by(&:conversation_id)
    end
  end
end
