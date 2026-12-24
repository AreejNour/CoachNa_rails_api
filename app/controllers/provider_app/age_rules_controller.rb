module ProviderApp
  # B: GET/PUT /provider/age-rules: the children's age ranges a private coach or academy takes and what each may book
  # ({ rules: [{ sportId|null, min, max, private, group, withAdults }], otherGenderMaxAge: 1-12|null }; PUT replaces the whole
  # list; D2: otherGenderMaxAge, up to what age a boy may join women-only sessions and a girl men-only ones, kept when left
  # out). The owner's; an academy's other coaches can't (BaseController). Editable when the place's sports are (incomplete or
  # approved).
  class AgeRulesController < BaseController
    # JSON wrapping would nest the body under "age_rule"; the list is read from the top level.
    wrap_parameters false

    def show
      raise ApiError.new(403, "age rules not available") unless AgeRulesRulesValidator::KINDS.include?(current_provider.kind)

      render_success({ rules: AgeRulesContext.rules(current_provider.id), otherGenderMaxAge: AgeRules.other_gender_max_age(current_provider) })
    end

    def update
      raise ApiError.new(409, "age rules not editable") unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)

      authorize!("branch.edit", branch: current_provider.branch)
      input = AgeRulesInputValidator.call!(params)
      render_success(SaveAgeRulesOrchestrator.call(provider: current_provider, input: input))
    end
  end
end
