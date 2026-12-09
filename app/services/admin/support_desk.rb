module Admin
  # The admin side of support tickets: reply, close, reopen and set status. A reply sets `answered` and tells
  # the opener (patient or coach) with a bell row and a push, written together through the outbox.
  # Input errors raise ApiError (the same body and photo rules as the apps).
  module SupportDesk
    REPLY_TITLE = { ar: "ردّ فريق الدعم على طلبك", en: "Support replied to your ticket" }.freeze
    STATUS_TITLES = {
      "resolved" => { ar: "تم حل طلبك", en: "Your ticket was resolved" },
      "closed" => { ar: "تم إغلاق طلبك", en: "Your ticket was closed" }
    }.freeze

    def self.reply!(ticket:, admin:, body:, photos:, now: Time.current)
      text = CoachApp::Support.body!(body)
      files = CoachApp::Support.photos!(photos)
      raise ApiError.new(400, "Write a reply or attach a photo.") if text.nil? && files.empty?

      CoachApp::Support.with_stored_photos(ticket.id, files) do |keys|
        SupportTicket.transaction do
          ticket.lock!
          message = ticket.messages.create!(author_type: "admin", author_id: admin.id, body: text,
                                            photo_keys: keys, created_at: now)
          ticket.update!(status: "answered", closed_at: nil, resolved_at: nil, last_activity_at: now)
          notify_opener!(ticket)
          message
        end
      end
    end

    def self.close!(ticket:, now: Time.current)
      ticket.update!(status: "closed", closed_at: now) unless ticket.status == "closed"
    end

    def self.reopen!(ticket:)
      ticket.update!(status: "open", closed_at: nil) if ticket.status == "closed"
    end

    # An admin sets the status directly. `resolved` stamps resolved_at, `closed` stamps closed_at, any
    # other value clears both; last_activity_at stays. Only resolved and closed tell the opener.
    def self.set_status!(ticket:, status:, now: Time.current)
      raise ApiError.new(422, "invalid status") unless SupportTicket::STATUSES.include?(status)

      SupportTicket.transaction do
        ticket.lock!
        ticket.update!(status: status,
                       resolved_at: (now if status == "resolved"),
                       closed_at: (now if status == "closed"))
        notify_opener!(ticket, STATUS_TITLES[status]) if STATUS_TITLES.key?(status)
      end
    end

    # The bell row and the push, in the caller's transaction (Outbox.push! writes both).
    def self.notify_opener!(ticket, title = REPLY_TITLE)
      CoachApp::Outbox.push!(
        payload: {
          recipient: { type: ticket.opener_type, id: ticket.opener_id },
          title: title,
          body: { ar: ticket.subject, en: ticket.subject },
          data: { ticketId: ticket.id, screen: "support_ticket" }
        },
        type: "support_reply"
      )
    end
    private_class_method :notify_opener!
  end
end
