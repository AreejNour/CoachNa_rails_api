module ProviderApp
  # Every finished or cancelled session that had a client, newest first, a page at a time, with the filters of the
  # app's "Session history". `scope` is the provider's slots (already narrowed for an academy coach).
  module SessionHistory
    PAGE_SIZE = 30
    STATUSES = %w[done moved cancelled].freeze
    UUID = CoachApp::Notifications::UUID
    # A seat that was held and never paid for is nobody who was in the session.
    WAS_IN = "(bookings.status = 'booked' OR bookings.cancelled_by IS NOT NULL)".freeze
    HAD_CLIENT = "EXISTS (SELECT 1 FROM bookings WHERE bookings.slot_id = session_slots.id AND #{WAS_IN})".freeze
    HAS_CLIENT = "EXISTS (SELECT 1 FROM bookings WHERE bookings.slot_id = session_slots.id AND bookings.status = 'booked')".freeze

    module_function

    # filters: q, coach_id, branch_id, sport (an id, SessionSport.parse), kind, status, from, to (ISO, `to` left out), before (the
    # last page's `nextBefore`).
    def call(provider:, scope:, filters:)
      owner = SessionList.stand_in(provider)
      slots = filtered(scope, filters, provider, owner)
      page = slots.order(starts_at: :desc, id: :desc)
      if filters[:before].present?
        at, id = cursor_of(filters[:before])
        page = page.where("(session_slots.starts_at, session_slots.id) < (?, ?)", at, id)
      end
      rows = page.limit(PAGE_SIZE + 1)
                 .includes(:branch, :coach, :rule, :sport, bookings: [ :client, :child, :replacement_requests, { switched_to: { slot: %i[branch coach] } } ]).to_a
      shown = rows.first(PAGE_SIZE)
      { sessions: shown.map { SessionList.json(_1, owner) }, total: slots.count,
        nextBefore: rows.size > PAGE_SIZE ? "#{shown.last.starts_at.utc.iso8601(6)}_#{shown.last.id}" : nil }
    end

    def filtered(scope, f, provider, owner)
      # A session waiting to be marked finished stays on Today and Schedule (decision D9).
      slots = scope.where(HAD_CLIENT)
                   .where("session_slots.finished_at IS NOT NULL OR session_slots.status = 'cancelled'")
      slots = SessionList.filter_by_coach(slots, f[:coach_id], owner) if f[:coach_id].present?
      slots = slots.where(branch_id: f[:branch_id]) if f[:branch_id].present?
      slots = slots.where(sport_id: f[:sport]) if f[:sport].present?
      slots = slots.where(kind: one_of(f[:kind], SlotParams::KINDS)) if f[:kind].present?
      slots = slots.where("session_slots.starts_at >= ?", time(f[:from])) if f[:from].present?
      slots = slots.where("session_slots.starts_at < ?", time(f[:to])) if f[:to].present?
      slots = slots.where(id: matching(scope, f[:q], provider, owner)) if f[:q].to_s.strip.present?
      case f[:status].present? && one_of(f[:status], STATUSES)
      when "done" then slots.where(status: "open").where(HAS_CLIENT)
      when "moved" then slots.where.not(rescheduled_at: nil)
      # Everyone leaving counts too: nobody was left to hold it for.
      when "cancelled" then slots.where("session_slots.status = 'cancelled' OR NOT #{HAS_CLIENT}")
      else slots
      end
    end

    # A client's or child's name, or the coach's (a private coach's own sessions carry no coach; `owner` is SessionList.stand_in).
    def matching(scope, text, provider, owner)
      people = Booking.where(provider_id: provider.id).where(WAS_IN).joins(:client).left_joins(:child)
      by_person, person_binds = Admin::Search.condition(text, names: %w[clients.full_name client_children.first_name])
      coach_sql, coach_binds = Admin::Search.condition(text, names: %w[name])
      coaches = GymUser.where(provider_id: provider.id).where(coach_sql, coach_binds).pluck(:id)
      coaches << nil if owner && coaches.include?(owner.id)
      scope.where(id: people.where(by_person, person_binds).select(:slot_id)).or(scope.where(coach_id: coaches)).select(:id)
    end

    def one_of(value, allowed) = allowed.include?(value) ? value : CoachApp::Input.invalid!

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      CoachApp::Input.invalid!
    end

    def cursor_of(value)
      stamp, id = value.to_s.split("_", 2)
      CoachApp::Input.invalid! unless UUID.match?(id.to_s)
      [ time(stamp), id ]
    end

    private_class_method :filtered, :matching, :one_of, :time, :cursor_of
  end
end
