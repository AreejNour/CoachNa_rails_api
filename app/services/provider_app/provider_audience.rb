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

    # Rules and upcoming unbooked slots of a type no longer offered move to the first one that is. Booked and held
    # sessions keep their type, clients and seats and take nobody new; past ones are never touched. Adding types
    # rewrites nothing.
    def set!(provider, value)
      list = parse(value)

      Provider.transaction do
        provider.update!(audiences: list)
        if list.size < Provider::AUDIENCES.size
          ProviderApp::SlotGenerator.lock_upcoming!(provider)
          move_removed!(provider)
          close_held_mismatches!(provider)
        end
      end
      provider
    end

    def move_removed!(provider)
      provider.availability_rules.where.not(audience: provider.audiences).order(:id).each do |rule|
        ProviderApp::SlotGenerator.lock_rule!(rule)
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(audience: provider.audiences.first)
        ProviderApp::SlotGenerator.settle_kept!(rule)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      # One-off, moved and handed-over slots.
      provider.session_slots.where(booked_count: 0).where.not(audience: provider.audiences)
              .where("starts_at > ?", Time.current)
              .update_all(audience: provider.audiences.first, updated_at: Time.current)
    end
    private_class_method :move_removed!

    # `closed_at`, not fewer seats: a seat that frees up later must not be sold again either.
    def close_held_mismatches!(provider)
      ProviderApp::SlotGenerator.retire!(provider.session_slots.upcoming.open.held.where.not(audience: provider.audiences))
    end
    private_class_method :close_held_mismatches!
  end
end
