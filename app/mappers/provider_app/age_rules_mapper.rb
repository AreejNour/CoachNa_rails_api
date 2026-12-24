module ProviderApp
  # B: the saved list as provider_age_rules rows, every column set (CLAUDE.md 7).
  class AgeRulesMapper
    def self.call(provider_id:, input:, now:)
      input.rules.map do |r|
        { id: SecureRandom.uuid, provider_id: provider_id, sport_id: r.sport_id, min_age: r.min, max_age: r.max,
          private_ok: r.private_ok, group_ok: r.group_ok, with_adults_ok: r.with_adults_ok, created_at: now, updated_at: now }
      end
    end

    # D2: the place's own column, or nil when the save leaves it as it is.
    def self.place(input:, now:)
      return nil unless input.other_gender_given

      { children_other_gender_max_age: input.other_gender_max_age, updated_at: now }
    end
  end
end
