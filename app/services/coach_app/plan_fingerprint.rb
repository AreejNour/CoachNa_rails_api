require "digest"

module CoachApp
  # A SHA-256 of what a plan says to eat: option labels, meal slots and titles, and each
  # component's food, amount and kind. Ids, notes and import flags are left out, so editing
  # only those never makes a plan look different from the PDF it was imported from.
  # `options` is PlanInput's validated output, so values are already normalised ("150.00").
  module PlanFingerprint
    COMPONENT_FIELDS = %i[kind food_id quantity unit preparation macro macro_grams portion_group
                          portion_count free_text].freeze

    def self.call(options)
      canonical = options.map do |option|
        [ option[:label],
          option[:meals].map do |meal|
            [ meal[:slot], meal[:title], meal[:components].map { |c| COMPONENT_FIELDS.map { |f| c[f] } } ]
          end ]
      end
      Digest::SHA256.hexdigest(JSON.generate(canonical))
    end
  end
end
