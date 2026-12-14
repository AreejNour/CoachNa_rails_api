module ProviderApp
  # A provider (academy / private coach) declares who it is for: one or more audiences
  # (mixed, women, men, kids). Each session picks one of them. With a single audience it is
  # locked: that audience applies to every session.
  module ProviderAudience
    module_function

    # The provider's audiences in canonical order; an empty or unreadable list means all four.
    def audiences(provider)
      list = Provider.normalize_audiences(provider.audiences)
      list.empty? ? Provider::AUDIENCES.dup : list
    end

    def locked?(provider)
      audiences(provider).size == 1
    end

    # What a new session gets when nothing (or something not offered) was asked for.
    def fallback(provider)
      audiences(provider).first
    end

    # The requested audience when the provider offers it, else its first one.
    def for_session(provider, requested)
      allowed = audiences(provider)
      allowed.include?(requested.to_s) ? requested.to_s : allowed.first
    end

    # Saves the list. Weekly times and upcoming unbooked sessions for an audience that is no
    # longer offered move to the first one still offered; booked and past sessions are never
    # rewritten, and booked ones that no longer fit take no new bookings. Accepts the old single
    # value too (mixed = all four).
    def set!(provider, list)
      list = list == "mixed" ? Provider::AUDIENCES.dup : Array(list).map(&:to_s)
      CoachApp::Input.invalid! if list.empty? || !list.all? { Provider::AUDIENCES.include?(_1) }

      Provider.transaction do
        provider.update!(audiences: list)
        allowed = audiences(provider)
        if allowed.size < Provider::AUDIENCES.size
          ProviderApp::SlotGenerator.lock_upcoming!(provider)
          move_dropped!(provider, allowed)
          close_booked_mismatches!(provider, allowed)
        end
      end
      provider
    end

    def move_dropped!(provider, allowed)
      target = allowed.first
      provider.availability_rules.where.not(audience: allowed).find_each do |rule|
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(audience: target)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      provider.session_slots.where(booked_count: 0).where.not(audience: allowed)
              .where("rule_id IS NULL OR rescheduled_at IS NOT NULL OR coach_changed_at IS NOT NULL")
              .where("starts_at > ?", Time.current)
              .update_all(audience: target, updated_at: Time.current)
    end
    private_class_method :move_dropped!

    # Booked upcoming slots keep their audience and bookings but take no new ones.
    def close_booked_mismatches!(provider, allowed)
      provider.session_slots.where("starts_at > ? AND booked_count > 0", Time.current).where.not(audience: allowed)
              .update_all([ "capacity = booked_count, updated_at = ?", Time.current ])
    end
    private_class_method :close_booked_mismatches!
  end
end
