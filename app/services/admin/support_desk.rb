module Admin
  # The admin side of support tickets: reply and set status. A reply sets `answered` and tells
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
          notify_opener!(ticket, "reply")
          message
        end
      end
    end

    # An admin sets the status directly. `resolved` stamps resolved_at, `closed` stamps closed_at, any
    # other value clears both; last_activity_at stays. Only resolved and closed tell the opener.
    # Setting the status the ticket already has changes nothing (no push, no restamp). Returns whether it changed.
    def self.set_status!(ticket:, status:, now: Time.current)
      raise ApiError.new(422, "invalid status") unless SupportTicket::STATUSES.include?(status)

      SupportTicket.transaction do
        ticket.lock!
        next false if ticket.status == status

        ticket.update!(status: status,
                       resolved_at: (now if status == "resolved"),
                       closed_at: (now if status == "closed"))
        notify_opener!(ticket, status) if STATUS_TITLES.key?(status)
        true
      end
    end

    # The bell row and the push, in the caller's transaction. `event`: "reply", "resolved" or "closed".
    # A client: one Notify request (support.reply.client, R16, Task 14b); Node words it and reads the subject when it is sent.
    # A nutrition coach keeps today's Outbox.push!, which writes both (D7).
    def self.notify_opener!(ticket, event)
      if ticket.opener_type == "client"
        return Notify.call!(type: "support.reply.client", channels: %w[in_app push], to: { type: "client", id: ticket.opener_id },
                            refs: { ticketId: ticket.id }, facts: { event: event })
      end

      CoachApp::Outbox.push!(
        payload: {
          recipient: { type: ticket.opener_type, id: ticket.opener_id },
          title: event == "reply" ? REPLY_TITLE : STATUS_TITLES.fetch(event),
          body: { ar: ticket.subject, en: ticket.subject },
          data: { ticketId: ticket.id, screen: "support_ticket" }
        },
        type: "support_reply"
      )
    end
    private_class_method :notify_opener!
  end
end
