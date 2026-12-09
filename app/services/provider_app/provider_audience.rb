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
        apply_locked!(provider) if locked?(provider)
      end
      provider
    end

    def apply_locked!(provider)
      provider.availability_rules.find_each do |rule|
        ProviderApp::SlotGenerator.purge_future_open(rule)
        rule.update!(audience: provider.audience)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      provider.session_slots.where(rule_id: nil, booked_count: 0).where("starts_at > ?", Time.current)
              .update_all(audience: provider.audience, updated_at: Time.current)
    end
    private_class_method :apply_locked!
  end
end
