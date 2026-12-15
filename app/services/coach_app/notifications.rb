module CoachApp
  # The coach's in-app notifications on the shared `notifications` table (rows are written by Node
  # and by Outbox.push!). Lists are served in the reader's language, newest first, over a 90-day
  # window; the cursor is `<createdAtISO>_<id>`.
  module Notifications
    PAGE_SIZE = 50
    WINDOW = 90.days
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

    def self.unread_count(coach)
      visible(coach).where(read_at: nil).count
    end

    def self.list(coach, lang: nil, before: nil)
      page(visible(coach), lang: lang, before: before)
    end

    # One page of any list of notifications, newest first (also a provider's, see ProviderApp::Notifications).
    def self.page(scope, lang: nil, before: nil)
      scope = scope.order(created_at: :desc, id: :desc)
      if before.present?
        at, id = parse_cursor(before)
        scope = scope.where("(notifications.created_at, notifications.id) < (?, ?)", at, id)
      end
      rows = scope.limit(PAGE_SIZE + 1).to_a
      page = rows.first(PAGE_SIZE)
      { notifications: page.map { |n| dto(n, lang) },
        nextBefore: rows.size > PAGE_SIZE ? cursor(page.last) : nil }
    end

    def self.mark_read!(coach, id, lang: nil) = read!(mine(coach), id, lang: lang)

    def self.read!(scope, id, lang: nil)
      row = (UUID.match?(id.to_s) && scope.find_by(id: id)) || raise(ApiError.new(404, "not found"))
      row.update!(read_at: Time.current) unless row.read_at
      dto(row, lang)
    end

    def self.mark_all_read!(coach)
      { updated: in_bell(coach).where(read_at: nil).update_all(read_at: Time.current) }
    end

    def self.mark_seen(coach)
      Notification
        .where(recipient_type: "coach", recipient_id: coach.id, type: "new_client", read_at: nil)
        .update_all(read_at: Time.current)
      nil
    end

    def self.mine(coach) = Notification.where(recipient_type: "coach", recipient_id: coach.id)
    # Chat messages have their own unread badge on Messages, so the bell leaves them out.
    def self.in_bell(coach) = mine(coach).where.not(type: "new_message")
    def self.visible(coach) = in_bell(coach).where("notifications.created_at > ?", WINDOW.ago)

    def self.dto(row, lang)
      english = lang.to_s == "en"
      { id: row.id, type: row.type,
        title: (english && row.title_en.presence) || row.title,
        body: (english && row.body_en.presence) || row.body,
        data: row.data, readAt: row.read_at&.utc&.iso8601(3), createdAt: row.created_at.utc.iso8601(3) }
    end

    # Microsecond precision, so a page boundary never skips or repeats a row.
    def self.cursor(row) = "#{row.created_at.utc.iso8601(6)}_#{row.id}"

    def self.parse_cursor(value)
      stamp, id = value.to_s.split("_", 2)
      raise ArgumentError unless UUID.match?(id.to_s)

      [ Time.iso8601(stamp), id ]
    rescue ArgumentError
      raise ApiError.new(400, "validation failed")
    end

    private_class_method :mine, :in_bell, :visible, :dto, :cursor, :parse_cursor
  end
end
