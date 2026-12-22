module CoachApp
  module PlanImport
    # Turns the reader's untrusted raw hash into the PlanInput wire shape (string keys, camelCase).
    # Anything doubtful is kept but carries an importFlag the coach must clear before publishing;
    # anything PlanInput could not accept becomes a flagged text line. Pure: no network, no writes.
    class Normalizer
      UNITS = %w[g ml piece tbsp tsp cup].freeze
      MAX_OPTIONS = 5
      MAX_MEALS = 30
      MAX_ITEMS = 30
      FLAG_MAX = PlanInput::IMPORT_FLAG_MAX
      # Defence in depth: a text line that starts with an amount (optional bullet, digits incl.
      # Arabic-Indic, optional decimal, optional unit) is almost certainly a food we failed to
      # match, so it is flagged even when the model gave no doubt.
      AMOUNT_LINE = /\A[\s+\-•*]*[\d٠-٩]+(\.\d+)?\s*(g|gm|grams?|ml|جم|غ|مل)?(\b|\s|\z)/i
      # What we add to the plan ourselves, in the coach's language.
      WORDS = {
        "en" => {
          option: "Option %s", meal: "Meal %s",
          unmatched: "Couldn't match a food — pick one",
          no_unit: "Couldn't read the unit — check this line",
          wrong_unit: "Unit doesn't fit this food — check this line",
          check_amount: "Check this amount",
          too_long: "Plan was longer than Tamareeno allows — check the rest",
          unreadable: "(unreadable line)",
          unreadable_flag: "Couldn't read this line — check it"
        },
        "ar" => {
          option: "خيار %s", meal: "وجبة %s",
          unmatched: "لم نجد صنفًا مطابقًا — اختر واحدًا",
          no_unit: "لم نتمكن من قراءة الوحدة — راجع هذا السطر",
          wrong_unit: "الوحدة لا تناسب هذا الصنف — راجع هذا السطر",
          check_amount: "راجع هذه الكمية",
          too_long: "الخطة أطول مما يسمح به تمارينو — راجع الباقي",
          unreadable: "(سطر غير مقروء)",
          unreadable_flag: "لم نتمكن من قراءة هذا السطر — راجعه"
        }
      }.freeze

      def self.call(raw, visible_foods, lang: "en")
        new(visible_foods, lang).call(raw)
      end

      def initialize(visible_foods, lang)
        @visible = visible_foods
        @words = WORDS.fetch(lang)
        @arabic = lang == "ar"
      end

      def call(raw)
        raw = {} unless raw.is_a?(Hash)
        raw = raw.deep_stringify_keys
        all = hashes(raw["options"])
        kept = all.first(MAX_OPTIONS)
        options = kept.each_with_index.map { |o, i| option(o, i) }
        options.compact!
        flag_last_item(options.last) if all.length > MAX_OPTIONS && options.any?
        { notes: clean(raw["tips"], PlanInput::NOTES_PLAN_MAX), options: options,
          flag_count: options.sum { |o| o["meals"].sum { |m| m["components"].count { |c| c["importFlag"] } } } }
      end

      private

      def numbered(word, number)
        digits = @arabic ? number.to_s.gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] } : number
        format(@words[word], digits)
      end

      def option(raw, index)
        all = hashes(raw["meals"])
        meals = all.first(MAX_MEALS).each_with_index.filter_map { |m, i| meal(m, i) }
        return nil if meals.empty?

        meals.each_with_index do |m, i|
          m["position"] = i
          m["title"] ||= numbered(:meal, i + 1)
        end
        option = { "label" => clean(raw["label"], PlanInput::LABEL_MAX) || numbered(:option, index + 1),
                   "notes" => nil, "meals" => meals }
        flag_last_item(option) if all.length > MAX_MEALS
        option
      end

      def meal(raw, index)
        all = usable_items(raw["items"])
        items = all.first(MAX_ITEMS).map { |i| item(i) }
        return nil if items.empty?

        items.last["importFlag"] = join_flags(items.last["importFlag"], @words[:too_long]) if all.length > MAX_ITEMS
        slot = PlanInput::SLOTS.include?(raw["slot"]) ? raw["slot"] : nil
        { "slot" => slot, "position" => index,
          "title" => clean(raw["title"], PlanInput::TITLE_MAX),
          "notes" => nil, "components" => items }
      end

      def flag_last_item(option)
        last = option["meals"].last["components"].last
        last["importFlag"] = join_flags(last["importFlag"], @words[:too_long])
      end

      # Hash entries pass through; a non-blank string becomes a flagged text line; the rest is skipped.
      def usable_items(value)
        return [] unless value.is_a?(Array)

        value.filter_map do |v|
          if v.is_a?(Hash) then v
          elsif clean(v, 1) then { "kind" => "text", "text" => v, "_from_string" => true }
          end
        end
      end

      # `flags` holds system flags only; the model's doubt is added last and trimmed to fit.
      def item(raw)
        flags = []
        built = case raw["kind"]
        when "food" then food_item(raw, flags)
        when "macro" then macro_item(raw, flags)
        when "portion" then portion_item(raw, flags)
        end
        built ||= text_item(raw, flags)
        built["importFlag"] = combine(flags, clean(raw["doubt"], FLAG_MAX))
        built
      end

      def combine(flags, doubt)
        system = flags.join("; ")
        return doubt if system.empty?

        room = FLAG_MAX - system.length - 2
        full = doubt && room > 0 ? "#{system}; #{doubt.slice(0, room)}" : system
        full.slice(0, FLAG_MAX)
      end

      def food_item(raw, flags)
        food = @visible[raw["foodId"]]
        unit = raw["unit"]
        qty = raw["quantity"]
        unless food && UNITS.include?(unit) && (%w[g ml].include?(unit) || unit == food.household_unit)
          flags.unshift(@words[:unmatched]) if food.nil?
          flags.unshift(@words[:no_unit]) if food && !UNITS.include?(unit)
          flags.unshift(@words[:wrong_unit]) if food && UNITS.include?(unit)
          return nil
        end
        unless number?(qty) && qty >= PlanInput::QTY_MIN && qty <= PlanInput::QTY_MAX
          flags.unshift(@words[:check_amount])
          return nil
        end
        sane = %w[g ml].include?(unit) ? qty.between?(1, 2000) : qty.between?(0.25, 20)
        flags << @words[:check_amount] unless sane
        { "kind" => "food", "foodId" => raw["foodId"], "quantity" => qty, "unit" => unit,
          "preparation" => clean(raw["preparation"], PlanInput::PREP_MAX), "macro" => nil,
          "macroGrams" => nil, "portionGroup" => nil, "portionCount" => nil, "freeText" => nil }
      end

      def macro_item(raw, flags)
        grams = raw["grams"]
        unless PlanInput::MACROS.include?(raw["macro"]) && number?(grams) && grams >= PlanInput::MACRO_GRAMS_MIN &&
               grams <= PlanInput::MACRO_GRAMS_MAX
          flags.unshift(@words[:check_amount])
          return nil
        end
        flags << @words[:check_amount] unless grams.between?(1, 200)
        { "kind" => "macro", "foodId" => nil, "quantity" => nil, "unit" => nil, "preparation" => nil,
          "macro" => raw["macro"], "macroGrams" => grams, "portionGroup" => nil,
          "portionCount" => nil, "freeText" => nil }
      end

      def portion_item(raw, flags)
        count = raw["portionCount"]
        unless PlanInput::PORTION_GROUPS.include?(raw["portionGroup"]) && number?(count) && count >= PlanInput::PORTION_COUNT_MIN &&
               count <= PlanInput::PORTION_COUNT_MAX
          flags.unshift(@words[:check_amount])
          return nil
        end
        flags << @words[:check_amount] unless count.between?(0.25, 20)
        { "kind" => "portion", "foodId" => nil, "quantity" => nil, "unit" => nil, "preparation" => nil,
          "macro" => nil, "macroGrams" => nil, "portionGroup" => raw["portionGroup"],
          "portionCount" => count, "freeText" => nil }
      end

      def text_item(raw, flags)
        text = clean(raw["sourceLine"], PlanInput::FREE_TEXT_MAX) || clean(raw["text"], PlanInput::FREE_TEXT_MAX)
        text = clean(raw["text"], PlanInput::FREE_TEXT_MAX) if raw["_from_string"]
        # Anything we invented or replaced (unknown kind, blank text, bare string) must be checked.
        flags << @words[:unreadable_flag] if flags.empty? && (raw["kind"] != "text" || text.nil? || raw["_from_string"])
        flags << @words[:unmatched] if flags.empty? && raw["kind"] == "text" && clean(raw["doubt"], 1).nil? &&
                              text&.match?(AMOUNT_LINE)
        { "kind" => "text", "foodId" => nil, "quantity" => nil, "unit" => nil, "preparation" => nil,
          "macro" => nil, "macroGrams" => nil, "portionGroup" => nil, "portionCount" => nil,
          "freeText" => text || @words[:unreadable] }
      end

      def number?(value) = value.is_a?(Numeric) && value.finite?

      def hashes(value) = value.is_a?(Array) ? value.select { |v| v.is_a?(Hash) } : []

      # Trimmed, valid-encoding, null-free string cut to max; nil when nothing usable is left.
      def clean(value, max)
        return nil unless value.is_a?(String) && value.valid_encoding?

        text = value.delete("\0").strip
        text.empty? ? nil : text.slice(0, max)
      end

      def join_flags(existing, extra)
        return extra unless existing

        "#{existing.slice(0, FLAG_MAX - extra.length - 2)}; #{extra}"
      end
    end
  end
end
