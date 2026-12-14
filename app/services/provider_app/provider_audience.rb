module ProviderApp
  # A provider (academy / private coach) declares the session types it offers: any mix of mixed, women,
  # men and kids. Each session is for one of them; with only one type, every session gets it.
  module ProviderAudience
    module_function

    # The type every session gets, or nil when each session chooses.
    def only(provider)
      provider.audiences.first if provider.audiences.one?
    end

    # What a session starts as when nothing was chosen.
    def default_for(provider)
      provider.audiences.include?("mixed") ? "mixed" : provider.audiences.first
    end

    # The type a session is saved with. Refuses one the provider doesn't offer, rather than open it to others.
    def for_session(provider, requested)
      return only(provider) if only(provider)
      raise ApiError.new(400, "audience not offered") unless provider.audiences.include?(requested)

      requested
    end

    # A list of types, or one value as older apps send it (mixed = every type). In the order of AUDIENCES.
    def parse(value)
      list = value.is_a?(Array) ? value : (value == "mixed" ? Provider::AUDIENCES : [ value ])
      CoachApp::Input.invalid! unless list.any? && (list - Provider::AUDIENCES).empty?

      Provider::AUDIENCES & list
    end

    # Rules and upcoming unbooked slots of a type no longer offered move to the first one that is.
    # Booked and past sessions are never touched; adding types rewrites nothing.
    def set!(provider, value)
      list = parse(value)

      Provider.transaction do
        provider.update!(audiences: list)
        if list.size < Provider::AUDIENCES.size
          ProviderApp::SlotGenerator.lock_upcoming!(provider)
          move_removed!(provider)
          close_booked_mismatches!(provider)
        end
      end
      provider
    end

    def move_removed!(provider)
      provider.availability_rules.where.not(audience: provider.audiences).find_each do |rule|
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(audience: provider.audiences.first)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      # One-off, moved and handed-over slots, and those kept for a cancelled booking.
      provider.session_slots.where(booked_count: 0).where.not(audience: provider.audiences)
              .where("starts_at > ?", Time.current)
              .update_all(audience: provider.audiences.first, updated_at: Time.current)
    end
    private_class_method :move_removed!

    # Booked upcoming slots keep their audience and bookings but take no new ones.
    def close_booked_mismatches!(provider)
      provider.session_slots.where("starts_at > ? AND booked_count > 0", Time.current).where.not(audience: provider.audiences)
              .update_all([ "capacity = booked_count, updated_at = ?", Time.current ])
    end
    private_class_method :close_booked_mismatches!
  end
end
