module ProviderApp
  # B: the list of children's age ranges a private coach or academy saves (PUT /provider/age-rules, and the admin's form):
  # each { sportId (nil = all sports), min, max, private, group, withAdults }, ages whole years 1-17, youngest first, private or
  # group. Ranges of one sport (or of "all sports") may not share an age: "Age 6 is in two ranges". D2: `otherGenderMaxAge`, up
  # to what age a boy may join women-only sessions and a girl men-only ones: a whole number 1-12, or null for none; left out =
  # kept as it is. Every other refusal is a 400 "validation failed". Only what the request says; whether the sports are the
  # place's is AgeRulesRulesValidator's.
  class AgeRulesInputValidator
    MAX_RULES = 40
    UUID = ApplicationContext::UUID

    Rule = Data.define(:sport_id, :min, :max, :private_ok, :group_ok, :with_adults_ok)
    OTHER_GENDER_AGES = (1..12)

    # `other_gender_given`: false when the request left otherGenderMaxAge out (the place's setting stays).
    Input = Data.define(:rules, :other_gender_max_age, :other_gender_given) do
      def initialize(rules:, other_gender_max_age: nil, other_gender_given: false) = super
      def sport_ids = rules.filter_map(&:sport_id).uniq
    end

    def self.call!(params)
      raw = params[:rules]
      invalid! unless raw.is_a?(Array) && raw.size <= MAX_RULES && raw.all? { object?(_1) }

      rules = raw.map { rule(_1) }
      given = params.key?(:otherGenderMaxAge)
      max = params[:otherGenderMaxAge]
      invalid! unless !given || max.nil? || (max.is_a?(Integer) && OTHER_GENDER_AGES.cover?(max))
      overlap!(rules)
      Input.new(rules: rules, other_gender_max_age: max, other_gender_given: given)
    end

    def self.rule(raw)
      sport_id = raw[:sportId]
      invalid! unless sport_id.nil? || (sport_id.is_a?(String) && sport_id.match?(UUID))
      min, max = raw[:min], raw[:max]
      invalid! unless [ min, max ].all? { _1.is_a?(Integer) && ProviderAgeRule::AGES.cover?(_1) } && min <= max
      ticks = [ raw[:private], raw[:group], raw[:withAdults] ]
      invalid! unless ticks.all? { _1 == true || _1 == false } && (ticks[0] || ticks[1])

      Rule.new(sport_id: sport_id&.downcase, min: min, max: max, private_ok: ticks[0], group_ok: ticks[1], with_adults_ok: ticks[2])
    end

    # The youngest age two ranges of one sport share.
    def self.overlap!(rules)
      rules.group_by(&:sport_id).each_value do |list|
        list.sort_by(&:min).each_cons(2) do |a, b|
          raise ApiError.new(400, "Age #{b.min} is in two ranges", age: b.min) if b.min <= a.max
        end
      end
    end

    def self.object?(value) = value.is_a?(ActionController::Parameters) || value.is_a?(Hash)
    def self.invalid! = raise(ApiError.new(400, "validation failed"))
    private_class_method :rule, :overlap!, :object?, :invalid!
  end
end
