module ProviderApp
  # B: an owner (coach app) or the admin (provider page) saves a place's children's age rules as a whole list. Lock first, then
  # load, decide and save in one transaction; the list as saved is read back for the answer. Rule changes never touch bookings
  # already made: they apply to new bookings, switches and seat-wait offers. D2: with the rules, the place's age for children of
  # the other gender (when the input gives it). => { rules:, otherGenderMaxAge: }
  class SaveAgeRulesOrchestrator
    def self.call(provider:, input:)
      ActiveRecord::Base.transaction do
        # Load
        AgeRulesWriter.lock_place!(provider.id)
        context = AgeRulesContext.load(provider_id: provider.id)

        # Decide
        AgeRulesRulesValidator.call!(context, input)

        # Save
        now = Time.current
        AgeRulesWriter.save!(provider_id: provider.id, rows: AgeRulesMapper.call(provider_id: provider.id, input: input, now: now),
                             place: AgeRulesMapper.place(input: input, now: now))
      end
      max = input.other_gender_given ? input.other_gender_max_age : AgeRules.other_gender_max_age(provider)
      { rules: AgeRulesContext.rules(provider.id), otherGenderMaxAge: max }
    end
  end
end
