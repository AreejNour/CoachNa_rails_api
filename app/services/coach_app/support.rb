module CoachApp
  # The coach side of support tickets, on the shared support_tickets / support_messages tables
  # (Node serves patients the same shapes). A coach reaches only the tickets they opened; any
  # other id is a 404. Photos are stored at support/<ticketId>/<uuid>.<ext>, as Node does.
  module Support
    SUBJECT_MIN = 3
    SUBJECT_MAX = 120
    BODY_MAX = 4000
    MAX_PHOTOS = 3
    PREVIEW_LENGTH = 100
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    PHOTO_EXT = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp" }.freeze
    EXT_MIME = PHOTO_EXT.invert.merge("jpeg" => "image/jpeg").freeze

    # The coach's tickets, newest activity first.
    def self.list(coach)
      tickets = SupportTicket.opened_by("coach", coach.id).order(last_activity_at: :desc, id: :desc).to_a
      ids = tickets.map(&:id)
      last = SupportMessage.where(ticket_id: ids).select("DISTINCT ON (ticket_id) *")
                           .order(:ticket_id, created_at: :desc, id: :desc).index_by(&:ticket_id)
      unread = SupportMessage.joins(:ticket).where(ticket_id: ids, author_type: "admin")
                             .where("support_tickets.opener_last_read_at IS NULL OR " \
                                    "support_messages.created_at > support_tickets.opener_last_read_at")
                             .distinct.pluck(:ticket_id).to_set
      { tickets: tickets.map { |t| list_item(t, last[t.id], unread.include?(t.id)) } }
    end

    # Opens a ticket with its first message. The linked subscription must be one the coach can see.
    def self.create!(coach, params, now: Time.current)
      topic = params[:topic]
      raise ApiError.new(400, "validation failed") unless SupportTicket::TOPICS.include?(topic)

      subject = subject!(params[:subject])
      body = body!(params[:body])
      photos = photos!(params[:photos])
      raise ApiError.new(400, "validation failed") if body.nil? && photos.empty?
      raise ApiError.new(422, "invalid link") if params[:paymentId].present?

      subscription_id = params[:subscriptionId].presence
      raise ApiError.new(400, "validation failed") if subscription_id && !subscription_id.to_s.match?(UUID)
      if subscription_id && !Subscriptions.visible_to_coach(coach).exists?(id: subscription_id)
        raise ApiError.new(422, "invalid link")
      end

      ticket_id = SecureRandom.uuid
      with_stored_photos(ticket_id, photos) do |keys|
        SupportTicket.transaction do
          ticket = SupportTicket.create!(
            id: ticket_id, opener_type: "coach", opener_id: coach.id, topic: topic, subject: subject,
            status: "open", subscription_id: subscription_id, last_activity_at: now, created_at: now,
            opener_last_read_at: now,
          )
          ticket.messages.create!(author_type: "coach", author_id: coach.id, body: body, photo_keys: keys,
                                  created_at: now)
          detail(ticket)
        end
      end
    end

    # The thread; opening it marks support's replies read.
    def self.show(coach, ticket_id, now: Time.current)
      ticket = find_owned!(coach, ticket_id)
      ticket.update_columns(opener_last_read_at: now)
      detail(ticket)
    end

    # The coach replies; returns the whole thread. Any reply (re)opens the ticket, a closed one included.
    def self.reply!(coach, ticket_id, params, now: Time.current)
      body = body!(params[:body])
      photos = photos!(params[:photos])
      raise ApiError.new(400, "validation failed") if body.nil? && photos.empty?

      ticket = find_owned!(coach, ticket_id)
      with_stored_photos(ticket.id, photos) do |keys|
        SupportTicket.transaction do
          ticket.lock!
          ticket.messages.create!(author_type: "coach", author_id: coach.id, body: body,
                                  photo_keys: keys, created_at: now)
          ticket.update!(status: "open", closed_at: nil, resolved_at: nil, last_activity_at: now,
                         opener_last_read_at: now)
          detail(ticket)
        end
      end
    end

    # Closing is not activity: last_activity_at stays. Returns the whole thread.
    def self.close!(coach, ticket_id, now: Time.current)
      ticket = find_owned!(coach, ticket_id)
      ticket.update!(status: "closed", closed_at: now, resolved_at: nil) unless ticket.status == "closed"
      detail(ticket)
    end

    # One photo of a message in one of the coach's tickets: a signed URL, or the bytes.
    def self.photo(coach, ticket_id, message_id, index)
      ticket = find_owned!(coach, ticket_id)
      download(ticket, message_id, index) || raise(ApiError.new(404, "not found"))
    end

    # A photo of a message in `ticket`, for the coach app and the admin panel. Nil when absent.
    # `mime` comes from the stored key's extension.
    def self.download(ticket, message_id, index)
      message = ticket.messages.find_by(id: message_id)
      key = message && index.to_s.match?(/\A\d+\z/) ? message.photo_keys[index.to_i] : nil
      return nil unless key

      url = Storage.current.download_url(key, 300)
      { mime: mime_for(key), url: url, bytes: url ? nil : Storage.current.read(key) }
    rescue Storage::NotFound, Storage::InvalidKey
      nil
    end

    def self.mime_for(key) = EXT_MIME[File.extname(key.to_s).delete_prefix(".").downcase]

    # Checked uploads (jpeg/png/webp by magic bytes, the chat size cap, at most 3): [[file, mime]].
    # `photos` is what Rails parsed from `photos[]`: an array, a single file, or an indexed hash.
    def self.photos!(photos)
      files =
        case photos
        when nil, "" then []
        when Array then photos
        when ActionController::Parameters then photos.to_unsafe_h.values
        when Hash then photos.values
        else [ photos ]
        end
      raise ApiError.new(400, "too many photos") if files.size > MAX_PHOTOS

      files.map { |file| [ file, check_photo!(file) ] }
    end

    # Stores the photos, yields their keys, and removes them again if the block fails.
    def self.with_stored_photos(ticket_id, photos)
      keys = []
      begin
        photos.each do |file, mime|
          key = "support/#{ticket_id}/#{SecureRandom.uuid}.#{PHOTO_EXT.fetch(mime)}"
          Storage.current.put(key, file.read, mime_type: mime)
          keys << key
        end
        yield keys
      rescue StandardError
        keys.each do |key|
          Storage.current.delete(key)
        rescue StandardError
          nil
        end
        raise
      end
    end

    # A message body: nil when blank, else trimmed and at most BODY_MAX characters.
    def self.body!(value)
      return nil if value.nil? || value == ""

      text = Input.text(value).strip
      return nil if text.empty?
      raise ApiError.new(400, "validation failed") if text.length > BODY_MAX

      text
    end

    def self.subject!(value)
      subject = Input.trimmed(value, max: SUBJECT_MAX)
      raise ApiError.new(400, "validation failed") if subject.length < SUBJECT_MIN

      subject
    end
    private_class_method :subject!

    def self.check_photo!(file)
      raise ApiError.new(400, "validation failed") unless file.respond_to?(:read) && file.respond_to?(:content_type)

      mime = file.content_type.to_s.split(";").first.to_s.strip.downcase
      raise ApiError.new(400, "unsupported file type") unless PHOTO_EXT.key?(mime)
      raise ApiError.new(400, "file too large") if file.size > ENV.fetch("UPLOAD_MAX_BYTES", 8_000_000).to_i

      head = file.read(12).to_s.b
      file.rewind
      raise ApiError.new(400, "file content does not match its type") unless magic_matches?(mime, head)

      mime
    end
    private_class_method :check_photo!

    def self.magic_matches?(mime, head)
      case mime
      when "image/jpeg" then head.start_with?("\xFF\xD8\xFF".b)
      when "image/png" then head.start_with?("\x89PNG".b)
      when "image/webp" then head.start_with?("RIFF".b) && head.byteslice(8, 4) == "WEBP".b
      else false
      end
    end
    private_class_method :magic_matches?

    def self.find_owned!(coach, ticket_id)
      SupportTicket.opened_by("coach", coach.id).find_by(id: ticket_id.to_s) ||
        raise(ApiError.new(404, "ticket not found"))
    end
    private_class_method :find_owned!

    def self.detail(ticket)
      { ticket: ticket_json(ticket), messages: ticket.messages.reload.map { |m| message_json(m) } }
    end
    private_class_method :detail

    def self.ticket_json(ticket)
      {
        id: ticket.id, topic: ticket.topic, subject: ticket.subject, status: ticket.status,
        createdAt: ticket.created_at.iso8601, closedAt: ticket.closed_at&.iso8601,
        subscriptionId: ticket.subscription_id, paymentId: ticket.payment_id
      }
    end
    private_class_method :ticket_json

    def self.message_json(message)
      {
        id: message.id, authorType: message.author_type, body: message.body,
        photoUrls: message.photo_keys.each_index.map do |i|
          "/coach/support/tickets/#{message.ticket_id}/messages/#{message.id}/photos/#{i}"
        end,
        createdAt: message.created_at.iso8601
      }
    end
    private_class_method :message_json

    def self.list_item(ticket, last_message, unread)
      {
        id: ticket.id, topic: ticket.topic, subject: ticket.subject, status: ticket.status,
        lastActivityAt: ticket.last_activity_at.iso8601,
        lastMessagePreview: last_message&.body&.slice(0, PREVIEW_LENGTH),
        unreadFromSupport: unread
      }
    end
    private_class_method :list_item
  end
end
