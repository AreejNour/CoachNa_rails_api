module ProviderApp
  # Who hears about a replacement request's events, as notification requests (Notify): the words are the Node catalog's
  # (src/notify/catalog/replacements.ts), the same as the Node API's `replacementNotify`, in Rails' time text (clock "rails").
  # Staff open the session; the client gets an in-app row and a push. A gym's staff get the push only (the notify rules).
  #  - accepted / declined: the side that asked; withdrawn: the side that was asked; expired: both sides.
  #  - a staff cancel whose proposal ended unaccepted: also the "session cancelled" email.
  # (client_cancelled is the Node API's: a client cancels there.)
  module ReplacementNotify
    # `settlement`: for a staff cancel whose proposal ended unaccepted, what CancelSettlement gave back
    # ({type: "package", left:, total:} or {type: "refund", amount_piastres:}, or nil); the client hears the same outcome
    # as for a normal staff cancel, and the cancelled email goes out. Writes the requests in one insert.
    def self.call(event, request, settlement: nil)
      Notify.many!(requests(event, request, settlement: settlement))
    end

    def self.requests(event, request, settlement: nil)
      booking = request.booking
      slot = booking.slot
      provider = slot.provider
      client = booking.client
      handler = slot.coach_id ? provider.gym_users.find_by(id: slot.coach_id) : provider.gym_users.find_by(is_owner: true)
      requester = request.requested_by_type
      tell_staff = event == "expired" || (event == "accepted" && requester == "staff") ||
                   (event == "declined" && requester == "staff") || (event == "withdrawn" && requester == "client")
      tell_client = event == "expired" || (event == "accepted" && requester == "client") ||
                    (event == "declined" && requester == "client") || (event == "withdrawn" && requester == "staff")
      refs = { requestId: request.id }
      # The asked-about session's time, as it is now; an acceptance does not state it.
      old = event == "accepted" ? {} : { oldStartsAt: slot.starts_at.utc.iso8601(3) }
      deferred_cancel = request.cancel_kind == "staff" && %w[declined expired withdrawn].include?(event)
      outcome = deferred_cancel && settlement ? { outcome: ProviderApp::SessionCancellation.email_outcome(settlement) } : {}
      to_client = { type: "client", id: client.id }

      staff = tell_staff ? staff_recipients(slot, provider, requester == "staff" ? request.requested_by_id : nil) : []
      [
        *staff.map do |gym_user_id|
          { type: "replacement.#{event}.staff", channels: %w[in_app push], to: { type: "provider", id: gym_user_id }, refs: refs,
            facts: { clock: "rails", **old, **({ coachId: handler.id } if handler).to_h } }
        end,
        ({ type: "replacement.#{event}.client", channels: %w[in_app push], to: to_client, refs: refs, facts: { clock: "rails", **old, **outcome } } if tell_client),
        (cancelled_email(to_client, refs, slot, old, outcome) if deferred_cancel && client.email.present? && slot.branch_id)
      ].compact
    end

    # The deferred staff cancel's "session cancelled" email, as SessionNoticeService#cancelled sends one.
    def self.cancelled_email(to, refs, slot, old, outcome)
      reason = slot.cancel_reason.present? ? { reason: slot.cancel_reason } : {}
      { type: "replacement.session_cancelled.client", channels: %w[email], to: to, refs: refs, facts: { clock: "rails", **old, **reason, **outcome } }
    end

    # The slot's coach, or the owner when it has none (at an academy: no coach yet, so the owner, who runs the place, answers), plus `also_id` (the gym user who proposed the new
    # time, when staff did): deduped, removed users skipped.
    def self.staff_recipients(slot, provider, also_id = nil)
      owner = provider.gym_users.find_by(is_owner: true)
      ids = [ slot.coach_id || owner&.id, also_id ].compact.uniq
      provider.gym_users.where(id: ids).where.not(status: "removed").pluck(:id)
    end
  end
end
