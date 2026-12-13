module ProviderApp
  # A provider (academy / private coach) declares once who it is for. A locked audience
  # (women, men or kids) applies to every session; mixed leaves each session free to choose.
  module ProviderAudience
    module_function

    def locked?(provider)
      Provider::LOCKED_AUDIENCES.include?(provider.audience)
    end

    def for_session(provider, requested)
      locked?(provider) ? provider.audience : requested
    end

    # Changing to a locked audience rewrites every rule and the upcoming unbooked slots.
    # Booked and past sessions are never touched; mixed rewrites nothing.
    def set!(provider, audience)
      CoachApp::Input.invalid! unless Provider::AUDIENCES.include?(audience)

      Provider.transaction do
        provider.update!(audience: audience)
        if locked?(provider)
          ProviderApp::SlotGenerator.lock_upcoming!(provider)
          apply_locked!(provider)
          close_booked_mismatches!(provider)
        end
      end
      provider
    end

    def apply_locked!(provider)
      provider.availability_rules.find_each do |rule|
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(audience: provider.audience)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      provider.session_slots.where(booked_count: 0).where("rule_id IS NULL OR rescheduled_at IS NOT NULL OR coach_changed_at IS NOT NULL")
              .where("starts_at > ?", Time.current)
              .update_all(audience: provider.audience, updated_at: Time.current)
    end
    private_class_method :apply_locked!

    # Booked upcoming slots keep their audience and bookings but take no new ones.
    def close_booked_mismatches!(provider)
      provider.session_slots.where("starts_at > ? AND booked_count > 0 AND audience <> ?", Time.current, provider.audience)
              .update_all([ "capacity = booked_count, updated_at = ?", Time.current ])
    end
    private_class_method :close_booked_mismatches!
  end
end
