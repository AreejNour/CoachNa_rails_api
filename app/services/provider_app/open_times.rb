module ProviderApp
  # C: open times, the same as coaches_api src/training/open-times.ts decide / pickSession (both check
  # test/fixtures/files/open_time_cases.json), for the bookings an owner makes. Pure: no query.
  #
  # A weekly time can leave open whether a session is private or group (kinds) and who it is for (audiences); the first booking
  # of a session decides it, later bookings must fit. A time with one kind and one audience is today's weekly time.
  module OpenTimes
    KINDS = %w[private group].freeze
    AT_ONCE = (1..20)

    # Temporary (docs/temporary-code-to-remove.md, C row): whether migration 0134 (coaches_api drizzle/0134_open_times.sql) is
    # applied, from the columns Active Record already read (no query after the first). Without it every path is today's.
    def self.ready? = AvailabilityRule.column_names.include?("kinds") && SessionSlot.column_names.include?("decided_at")

    # The one-choice audience an open time keeps for older readers, as the availability_rules_mirror trigger: mixed when allowed.
    def self.mirror_audience(audiences) = audiences.include?("mixed") ? "mixed" : audiences.first

    # `child`: a ClientChild (date_of_birth, gender) or nil for the account holder; `asked`: whether the app asked who it is for.
    Person = Data.define(:gender, :child, :asked)
    # `kind`: "private" or "group"; `as`: the client's filter chip, "women", "men" or nil.
    Ask = Data.define(:kind, :as)
    # What a weekly time allows, and its sessions' start and sport (for a child's age rule).
    OpenTime = Data.define(:kinds, :audiences, :whole_place, :starts_at, :sport_id)
    # B's age rules (AgeRules::Rule list) and D2's other-gender age (nil = none).
    Ages = Data.define(:rules, :other_gender_max_age)
    # One session of the weekly time at that start; undecided: kind and audience nil (capacity 0).
    Slot = Data.define(:id, :place, :kind, :audience, :booked_count, :capacity, :starts_at, :sport_id)

    # What a booking makes of an undecided session of this time (owner, 2026-12-22); as Node's decide:
    # => { ok: true, kind:, audience: } or { ok: false, reason:, (min:,) (max:,) (age:) }; reasons as Node's OpenReason.
    def self.decide(person, ask, time, ages)
      kind = ask.kind.to_s
      return refusal("not_offered") unless time.kinds.map(&:to_s).include?(kind)

      audiences = time.audiences.map(&:to_s)
      audiences &= [ "women" ] if time.whole_place
      child = !person.child.nil?
      verdict = ->(audience) { person_verdict(person, kind, audience, time.starts_at, time.sport_id, ages) }
      decided = ->(audience) { { ok: true, kind: kind, audience: audience } }

      if child && audiences.include?("kids")
        ok, why = verdict.("kids")
        return ok ? decided.("kids") : refusal(why)
      end

      if ask.as
        as = ask.as.to_s
        unless child
          return refusal("gender_required") if person.gender.nil?
          return refusal("wrong_filter") if own_audience(person.gender) != as
        end
        return refusal("not_offered") unless audiences.include?(as)

        ok, why = verdict.(as)
        return decided.(as) if ok
        # A child of the other gender, beyond what D2 allows (or with no such age): the filter is not for them.
        return child && why[:reason] == "gender" ? refusal("wrong_filter") : refusal(why)
      end

      own = own_audience(person.gender)
      if !child && own.nil? && !audiences.include?("mixed") && (audiences & %w[women men]).any?
        return refusal("gender_required")
      end

      other = { "women" => "men", "men" => "women" }[own]
      candidates = (child ? [ "mixed", own, other ] : [ "mixed", own ]).compact.select { audiences.include?(_1) }
      first_refusal = nil
      candidates.each do |audience|
        ok, why = verdict.(audience)
        return decided.(audience) if ok

        first_refusal ||= why
      end
      return decided.("kids") if !child && !person.asked && audiences.include?("kids") && verdict.("kids").first
      child && first_refusal ? refusal(first_refusal) : refusal("not_offered")
    end

    # Which session of the time at that start a booking takes (owner, 2026-12-22, "Joining"); as Node's pickSession:
    # => { slot_id:, decides: } or nil (nothing fits: "Taken just now"). `_decided`: decide's successful answer, which the
    # caller writes when the session is decided here.
    def self.pick_session(sessions, person, ask, _decided, ages)
      kind = ask.kind.to_s
      as = ask.as&.to_s
      by_place = sessions.sort_by(&:place)
      join = by_place.find do |s|
        s.kind.to_s == kind && !s.audience.nil? && s.booked_count < s.capacity &&
          (as.nil? || s.audience.to_s == as || (!person.child.nil? && s.audience.to_s == "kids")) &&
          person_verdict(person, kind, s.audience.to_s, s.starts_at, s.sport_id, ages).first
      end
      return { slot_id: join.id, decides: false } if join

      open = by_place.find { _1.kind.nil? }
      open && { slot_id: open.id, decides: true }
    end

    # Node's personVerdict: the account holder by the gender rule (a kids session not for them once the app asked); a child by
    # AgeRules.verdict on the session's date in Cairo. => [true, nil] or [false, { reason:, ... }]
    def self.person_verdict(person, kind, audience, starts_at, sport_id, ages)
      if person.child.nil?
        return [ false, { reason: "not_for_you" } ] if audience == "kids" && person.asked
        return [ true, nil ] if SessionAudienceClients.audience_ok?(audience, person.gender)
        return [ false, { reason: "gender_required" } ] if person.gender.nil? && %w[women men].include?(audience)

        return [ false, { reason: "not_for_you" } ]
      end

      on = starts_at.in_time_zone("Africa/Cairo").to_date
      AgeRules.verdict(ages.rules, person.child, kind: kind, audience: audience, sport_id: sport_id, on: on,
                                                 other_gender_max_age: ages.other_gender_max_age)
    end

    def self.own_audience(gender) = { "female" => "women", "male" => "men" }[gender.to_s]

    def self.refusal(why) = why.is_a?(Hash) ? { ok: false, **why } : { ok: false, reason: why }
    private_class_method :person_verdict, :own_audience, :refusal
  end
end
