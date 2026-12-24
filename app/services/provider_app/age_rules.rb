# Query shape: a place's rules are read with their own small query by provider_id (provider_age_rules_provider_idx). Decision
# (B), approved by the project owner 2026-12-23 (docs/superpowers/plans/2026-12-22-b-age-rules.md, Task 0).
module ProviderApp
  # B: the children's age rule, the same as coaches_api src/training/age-rules.ts childVerdict (both check
  # test/fixtures/files/age_rule_cases.json), for the bookings an owner makes and the clients a new session tells.
  #
  # A child may join when some applicable rule covers their age on the session's date (Cairo), its tick allows the session's
  # kind (private_ok / group_ok), and the session is a kids one or the rule has with_adults_ok; then the gender rule as for
  # adults, except (D2) a boy in a women-only session and a girl in a men-only one up to the place's
  # children_other_gender_max_age (nil = none). A sport's own rules replace the all-sports ones for that sport. No applicable
  # rule: kids sessions only.
  module AgeRules
    Rule = Data.define(:sport_id, :min, :max, :private_ok, :group_ok, :with_adults_ok)

    def self.load(provider_id)
      ProviderAgeRule.where(provider_id: provider_id).pluck(:sport_id, :min_age, :max_age, :private_ok, :group_ok, :with_adults_ok)
                     .map { |sport_id, min, max, p, g, a| Rule.new(sport_id: sport_id, min: min, max: max, private_ok: p, group_ok: g, with_adults_ok: a) }
    end

    # D2: up to what age a boy may join the place's women-only sessions (group or pool) and a girl its men-only ones; nil = none.
    # It comes with the provider row the caller already has (no query).
    def self.other_gender_max_age(provider) = provider.children_other_gender_max_age

    def self.applicable(rules, sport_id)
      own = sport_id ? rules.select { _1.sport_id == sport_id } : []
      own.any? ? own : rules.select { _1.sport_id.nil? }
    end

    # => [true, nil] or [false, { reason:, (min:,) (max:,) age: }]; reasons as Node's: private_only, group_only, not_with_adults,
    # not_for_age, gender, and (D2) boys_up_to / girls_up_to with max: the place's age. `child`: responds to date_of_birth and
    # gender (ClientChild). `on`: the session's date in Cairo. `other_gender_max_age`: other_gender_max_age(provider).
    def self.verdict(rules, child, kind:, audience:, sport_id:, on:, other_gender_max_age:)
      age = child.age(on)
      list = applicable(rules, sport_id)
      if list.empty?
        return audience.to_s == "kids" ? [ true, nil ] : [ false, { reason: "not_with_adults", age: age } ]
      end

      rule = list.find { age.between?(_1.min, _1.max) }
      return [ false, { reason: "not_for_age", age: age } ] unless rule
      return [ false, { reason: "group_only", min: rule.min, max: rule.max, age: age } ] if kind.to_s == "private" && !rule.private_ok
      return [ false, { reason: "private_only", min: rule.min, max: rule.max, age: age } ] if kind.to_s == "group" && !rule.group_ok
      return [ false, { reason: "not_with_adults", age: age } ] if audience.to_s != "kids" && !rule.with_adults_ok
      return [ true, nil ] if SessionAudienceClients.audience_ok?(audience, child.gender)
      return [ false, { reason: "gender", age: age } ] unless other_gender?(audience, child.gender) && other_gender_max_age
      return [ true, nil ] if age <= other_gender_max_age

      [ false, { reason: child.gender == "male" ? "boys_up_to" : "girls_up_to", max: other_gender_max_age, age: age } ]
    end

    # A boy in a women-only session, or a girl in a men-only one.
    def self.other_gender?(audience, gender)
      (audience.to_s == "women" && gender == "male") || (audience.to_s == "men" && gender == "female")
    end

    # The same rule as SQL on a child row `ch` (date_of_birth, gender), their age counted on `on_sql` (an SQL date): an OR of
    # the ranges that allow this kind and audience, built from the loaded rows.
    def self.sql(rules, kind:, audience:, sport_id:, on_sql:, other_gender_max_age:)
      list = applicable(rules, sport_id)
      return audience.to_s == "kids" ? "TRUE" : "FALSE" if list.empty?

      fits = list.select { |r| (kind.to_s == "private" ? r.private_ok : r.group_ok) && (audience.to_s == "kids" || r.with_adults_ok) }
      return "FALSE" if fits.empty?

      age = "date_part('year', age(#{on_sql}, ch.date_of_birth))"
      ranges = fits.map { |r| "#{age} BETWEEN #{r.min.to_i} AND #{r.max.to_i}" }.join(" OR ")
      "((#{ranges}) AND #{gender_sql(audience, other_gender_max_age, age)})"
    end

    # D2: with the place's age, a boy (women) or a girl (men) up to it too.
    def self.gender_sql(audience, other_gender_max_age, age)
      upto = ->(gender) { other_gender_max_age ? " OR (ch.gender = '#{gender}' AND #{age} <= #{other_gender_max_age.to_i})" : "" }
      case audience.to_s
      when "mixed", "kids" then "TRUE"
      when "women" then "(ch.gender = 'female'#{upto.('male')})"
      when "men" then "(ch.gender = 'male'#{upto.('female')})"
      else "FALSE"
      end
    end
    private_class_method :gender_sql, :other_gender?
  end
end
