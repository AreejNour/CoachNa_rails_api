# TEMPORARY (notification service, Task 14c; remove in Task 15): today's training chat, copied before the switch to Notify,
# so the old-vs-new comparison (test/notify/training_chat_compare_test.rb) can run the old way.
# Unchanged except the namespace: ProviderApp::OldNotify, so ProviderApp's constants are still found.
module ProviderApp
  module OldNotify
    # The staff side of the training chat (a client chatting with an academy or private coach), in the
    # shared conversations/messages tables (kind 'training', one per client + provider). Mirrors the Node
    # client side (src/chat/training-chat-access.ts): who sees a chat, when it is open, and the labels.
    #
    # Staff who see a client's chat: the provider's owner(s), plus (academies only) each coach with a
    # 'booked' booking by that client on a non-cancelled slot they coach. Gyms have no chat (404).
    # Open while now <= max(A, B) + 7 days: A = latest ends_at of the client's active/ended training
    # subscriptions with this provider, B = latest ends_at of their booked, non-cancelled sessions here.
    # Closed chats are read-only (a send is a 409 "chat closed").
    # Each staff member's read cursor is a conversation_staff_reads row; unread = client messages after it.
    module TrainingChat
      GRACE = 7.days
      PAGE_SIZE = 50
      MAX_BODY = 2000
      UUID = CoachApp::Chat::UUID
      PHOTO_EXT = CoachApp::Chat::PHOTO_EXT

      # ---- access ------------------------------------------------------------------------------

      def self.require_chat_provider!(provider)
        raise ApiError.new(404, "not found") unless %w[academy trainer].include?(provider.kind)
      end

      def self.live_bookings(provider)
        Booking.where(provider_id: provider.id, status: "booked").joins(:slot).where.not(session_slots: { status: "cancelled" })
      end

      def self.staff_ids(provider, client_id)
        ids = GymUser.current.where(provider_id: provider.id, is_owner: true).pluck(:id)
        if provider.kind == "academy"
          coach_ids = live_bookings(provider).where(client_id: client_id).where.not(session_slots: { coach_id: nil }).distinct.pluck("session_slots.coach_id")
          ids |= GymUser.current.where(provider_id: provider.id, id: coach_ids).pluck(:id)
        end
        ids
      end

      # Any tie between the client and the provider (conversation, package or booked session).
      def self.related?(provider, client_id)
        Conversation.training.where(provider_id: provider.id, client_id: client_id).exists? ||
          training_subscriptions(provider).where(client_id: client_id).exists? ||
          live_bookings(provider).where(client_id: client_id).exists?
      end

      def self.training_subscriptions(provider)
        Subscription.where(partner_type: "training", provider_id: provider.id, status: %w[active ended])
      end

      # 404 unless the client is this provider's and this staff member may see their chat.
      def self.authorize!(user, provider, client_id)
        require_chat_provider!(provider)
        raise ApiError.new(404, "not found") unless client_id.to_s.match?(UUID) && user.provider_id == provider.id
        raise ApiError.new(404, "not found") unless related?(provider, client_id)
        raise ApiError.new(404, "not found") unless staff_ids(provider, client_id).include?(user.id)
      end
      private_class_method :authorize!

      # Who stopped the messages: "us" (this place) or "them" (the client); nil when nobody did. The place's own block comes first:
      # it is the one it can lift. A block touches messages only, never a session.
      def self.blocked_by(conv)
        return if conv.nil?

        conv.blocked_by_staff_at ? "us" : ("them" if conv.blocked_by_client_at)
      end

      # Stops or lets through the messages with this client. Any staff member who sees the chat may.
      def self.block!(user, provider, client_id, blocked:)
        authorize!(user, provider, client_id)
        saved = ChatBlockWriter.save!(provider_id: provider.id, client_id: client_id, user_id: user.id, blocked: blocked)
        raise ApiError.new(404, "no conversation") unless saved

        { blocked: blocked }
      end

      def self.open?(provider, client_id, now = Time.current)
        open_map(provider, [ client_id ], now)[client_id] || false
      end

      # Never for a client who deleted their account: nobody is there to read it.
      def self.open_map(provider, client_ids, now)
        gone = Client.where(id: client_ids).where.not(deleted_at: nil).ids
        subs = training_subscriptions(provider).where(client_id: client_ids).group(:client_id).maximum(:ends_at)
        sessions = live_bookings(provider).where(client_id: client_ids).group(:client_id).maximum("session_slots.ends_at")
        client_ids.to_h do |id|
          last = [ subs[id], sessions[id] ].compact.max
          [ id, !last.nil? && now <= last + GRACE && gone.exclude?(id) ]
        end
      end

      # ---- list --------------------------------------------------------------------------------

      def self.list(user, provider, q: nil, now: Time.current)
        require_chat_provider!(provider)
        empty = { chats: [] }
        return empty unless user.provider_id == provider.id

        client_ids = candidate_client_ids(user, provider)
        return empty if client_ids.empty?

        clients = Client.where(id: client_ids)
        term = q.to_s.strip
        clients = clients.where("clients.full_name ILIKE ?", "%#{Client.sanitize_sql_like(term)}%") if term.present?
        clients = clients.to_a
        ids = clients.map(&:id)
        convs = Conversation.training.where(provider_id: provider.id, client_id: ids).index_by(&:client_id)
        opens = open_map(provider, ids, now)
        # One query each for every row's last message and unread count (not one per client).
        lasts = last_messages(convs.values.map(&:id))
        clients = clients.select { |c| opens[c.id] || (convs[c.id] && lasts[convs[c.id].id]) }
        unreads = unread_counts(user, convs.values_at(*clients.map(&:id)).compact.map(&:id))
        links = TrainingChatLink.build(provider, clients.map(&:id), now, coach_id: coach_viewer_id(user, provider))
        chats = clients.map do |c|
          conv = convs[c.id]
          {
            conversationId: conv&.id, clientId: c.id, clientName: c.full_name,
            lastMessage: conv && last_message(lasts[conv.id], user),
            lastMessageAt: conv&.last_message_at&.iso8601,
            unread: conv ? unreads.fetch(conv.id, 0) : 0,
            open: opens[c.id] && blocked_by(conv).nil?, link: links[c.id], blocked: blocked_by(conv)
          }
        end
        { chats: chats.sort_by { |c| [ c[:lastMessageAt] ? 0 : 1, c[:lastMessageAt] ? -Time.iso8601(c[:lastMessageAt]).to_f : 0, c[:clientName].to_s ] } }
      end

      # An academy coach (not the owner) sees the next session with them; owners and trainers see the provider's.
      def self.coach_viewer_id(user, provider)
        provider.kind == "academy" && !user.is_owner ? user.id : nil
      end
      private_class_method :coach_viewer_id

      def self.candidate_client_ids(user, provider)
        if user.is_owner
          conv = Conversation.training.where(provider_id: provider.id).pluck(:client_id)
          subs = training_subscriptions(provider).pluck(:client_id)
          sessions = live_bookings(provider).pluck(:client_id)
          (conv + subs + sessions).uniq
        elsif provider.kind == "academy"
          live_bookings(provider).where(session_slots: { coach_id: user.id }).distinct.pluck(:client_id)
        else
          []
        end
      end
      private_class_method :candidate_client_ids

      # The newest message of each conversation, keyed by conversation id.
      def self.last_messages(conversation_ids)
        return {} if conversation_ids.empty?

        Message.where(conversation_id: conversation_ids)
               .select("DISTINCT ON (messages.conversation_id) messages.*")
               .order(Arel.sql("messages.conversation_id, messages.sent_at DESC, messages.id DESC"))
               .index_by(&:conversation_id)
      end
      private_class_method :last_messages

      # Client messages after this staff member's read cursor, per conversation id.
      def self.unread_counts(user, conversation_ids)
        return {} if conversation_ids.empty?

        join = Message.sanitize_sql_array([
          "LEFT JOIN conversation_staff_reads r ON r.conversation_id = messages.conversation_id AND r.gym_user_id = ?", user.id
        ])
        Message.where(conversation_id: conversation_ids, sender_type: "client").joins(join)
               .where("r.last_read_at IS NULL OR messages.sent_at > r.last_read_at")
               .group("messages.conversation_id").count
      end
      private_class_method :unread_counts

      def self.last_message(m, user)
        m && { body: (m.body unless m.hidden_at), photo: m.photo? && m.hidden_at.nil?, fromMe: m.sender_type == "staff" && m.sender_id == user.id, hidden: !m.hidden_at.nil? }
      end
      private_class_method :last_message

      def self.unread_count(conv, last_read_at)
        scope = conv.messages.where(sender_type: "client")
        scope = scope.where("messages.sent_at > ?", last_read_at) if last_read_at
        scope.count
      end
      private_class_method :unread_count

      # ---- messages ----------------------------------------------------------------------------

      def self.messages(user, provider, client_id, before: nil, now: Time.current)
        authorize!(user, provider, client_id)
        open = open?(provider, client_id, now)
        conv = find_conversation(provider, client_id)
        if conv.nil?
          raise ApiError.new(404, "no conversation") unless open

          # Reading never creates the conversation: the first message does.
          return { conversationId: nil, open: true, blocked: nil, hasMore: false, unread: 0, messages: [] }
        end
        scope = conv.messages.order(sent_at: :desc, id: :desc)
        if before.present?
          cursor = (before.to_s.match?(UUID) && conv.messages.find_by(id: before)) || raise(ApiError.new(404, "not found"))
          scope = scope.where("(messages.sent_at, messages.id) < (?, ?)", cursor.sent_at, cursor.id)
        end
        rows = scope.limit(PAGE_SIZE + 1).to_a
        page = rows.first(PAGE_SIZE).reverse
        cursor_at = ConversationStaffRead.find_by(conversation_id: conv.id, gym_user_id: user.id)&.last_read_at
        json = TrainingChatJson.new(provider, client_id, user, cursor_at)
        {
          conversationId: conv.id, open: open && blocked_by(conv).nil?, blocked: blocked_by(conv), hasMore: rows.size > PAGE_SIZE,
          unread: unread_count(conv, cursor_at),
          messages: page.map { |m| json.call(m) }
        }
      end

      def self.mark_read!(user, provider, client_id, now: Time.current)
        authorize!(user, provider, client_id)
        conv = find_conversation(provider, client_id)
        return { readAt: nil } unless conv

        upsert_read!(conv.id, user.id, now)
        { readAt: now.iso8601 }
      end

      def self.upsert_read!(conversation_id, gym_user_id, now)
        ConversationStaffRead.upsert(
          { conversation_id: conversation_id, gym_user_id: gym_user_id, last_read_at: now },
          unique_by: %i[conversation_id gym_user_id]
        )
      end
      private_class_method :upsert_read!

      # ---- sending -----------------------------------------------------------------------------

      # Returns [message_json, created]: created is false when a retried clientRef found its message.
      def self.send_text!(user, provider, client_id, body:, client_ref: nil, now: Time.current)
        authorize!(user, provider, client_id)
        text = body.to_s.strip
        raise ApiError.new(400, "validation failed") if text.empty? || text.length > MAX_BODY
        raise ApiError.new(422, "rude words") if Insults.in?(text)
        raise ApiError.new(400, "validation failed") if client_ref.present? && !client_ref.to_s.match?(UUID)

        deliver!(user, provider, client_id, client_ref, now, preview: text, photo: false) do |conv|
          conv.messages.create!(sender_type: "staff", sender_id: user.id, body: text, client_ref: client_ref.presence, sent_at: now)
        end
      end

      # The file goes to storage before the locked transaction (like Node). It is deleted again on any
      # error after the put and when the transaction finds the clientRef already stored.
      def self.send_photo!(user, provider, client_id, file, client_ref: nil, now: Time.current)
        authorize!(user, provider, client_id)
        mime = CoachApp::Chat.check_photo!(file)
        raise ApiError.new(400, "validation failed") if client_ref.present? && !client_ref.to_s.match?(UUID)
        raise ApiError.new(409, "chat closed") unless open?(provider, client_id, now)

        json = TrainingChatJson.new(provider, client_id, user, nil)
        conv = ensure_conversation(provider, client_id)
        if client_ref.present? && (existing = conv.messages.find_by(client_ref: client_ref))
          return [ json.call(existing), false ]
        end

        id = SecureRandom.uuid
        key = "chat/#{conv.id}/#{id}.#{PHOTO_EXT.fetch(mime)}"
        Storage.current.put(key, file.read, mime_type: mime)
        begin
          Conversation.transaction do
            locked = Conversation.training.lock.find(conv.id)
            if client_ref.present? && (existing = locked.messages.find_by(client_ref: client_ref))
              delete_quietly(key) # a concurrent retry stored it first
              return [ json.call(existing), false ]
            end
            raise ApiError.new(409, "chat blocked") if blocked_by(locked)

            message = locked.messages.create!(id: id, sender_type: "staff", sender_id: user.id, attachment_key: key,
                                              attachment_mime: mime, client_ref: client_ref.presence, sent_at: now)
            locked.update!(last_message_at: now)
            notify_client!(locked, provider, client_id, "صورة", true)
            [ json.call(message), true ]
          end
        rescue StandardError
          delete_quietly(key)
          raise
        end
      end

      def self.delete_quietly(key)
        Storage.current.delete(key) if key
      rescue StandardError
        nil
      end
      private_class_method :delete_quietly

      def self.deliver!(user, provider, client_id, client_ref, now, preview:, photo:)
        raise ApiError.new(409, "chat closed") unless open?(provider, client_id, now)

        Conversation.transaction do
          conv = ensure_conversation(provider, client_id)
          # FOR UPDATE: serialises a retry and the client-notification collapse below.
          conv = Conversation.training.lock.find(conv.id)
          json = TrainingChatJson.new(provider, client_id, user, nil)
          if client_ref.present? && (existing = conv.messages.find_by(client_ref: client_ref))
            return [ json.call(existing), false ]
          end
          raise ApiError.new(409, "chat blocked") if blocked_by(conv)

          message = yield conv
          conv.update!(last_message_at: now)
          notify_client!(conv, provider, client_id, preview, photo)
          [ json.call(message), true ]
        end
      end
      private_class_method :deliver!

      # Same rule as the nutrition coach -> client message: at most one unread `new_message` row per
      # conversation, so a second message while one is unread sends no new push or row.
      def self.notify_client!(conv, provider, client_id, preview, photo)
        unread = Notification
          .where(recipient_type: "client", recipient_id: client_id, type: "new_message", read_at: nil)
          .where("data->>'conversationId' = ?", conv.id).exists?
        return if unread

        data = { screen: "training_chat", conversationId: conv.id, providerId: provider.id }
        if Client.where(id: client_id, status: "active").exists?
          body = photo ? { ar: "صورة", en: "Photo" } : { ar: preview[0, 100], en: preview[0, 100] }
          CoachApp::Outbox.push!(
            payload: { recipient: { type: "client", id: client_id }, title: { ar: provider.name, en: provider.name },
                       body: body, data: data },
            type: "new_message"
          )
        else
          # A client who can't be pushed still gets the in-app row.
          body_ar = photo ? "صورة" : preview[0, 100]
          body_en = photo ? "Photo" : preview[0, 100]
          Notification.create!(recipient_type: "client", recipient_id: client_id, type: "new_message",
                               title: provider.name, title_en: provider.name, body: body_ar, body_en: body_en,
                               data: data.stringify_keys)
        end
      end
      private_class_method :notify_client!

      # ---- photo -------------------------------------------------------------------------------

      def self.photo(user, provider, client_id, message_id)
        authorize!(user, provider, client_id)
        conv = find_conversation(provider, client_id)
        message = conv && message_id.to_s.match?(UUID) && conv.messages.find_by(id: message_id)
        raise ApiError.new(404, "not found") unless message&.attachment_key && message.hidden_at.nil?

        url = Storage.current.download_url(message.attachment_key, 300)
        { mime: message.attachment_mime, url: url, bytes: url ? nil : Storage.current.read(message.attachment_key) }
      rescue Storage::NotFound, Storage::InvalidKey
        raise ApiError.new(404, "not found")
      end

      # ---- conversations -----------------------------------------------------------------------

      def self.find_conversation(provider, client_id)
        Conversation.training.find_by(client_id: client_id, provider_id: provider.id)
      end

      # Idempotent: the partial unique index (client, provider) where kind = 'training' makes a race a no-op.
      def self.ensure_conversation(provider, client_id)
        Conversation.insert({ kind: "training", client_id: client_id, provider_id: provider.id },
                            unique_by: :conversations_training_client_provider)
        find_conversation(provider, client_id)
      end
    end
  end
end
