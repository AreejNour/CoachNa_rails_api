module ProviderApp
  # The sport of weekly times, sessions and packages. The provider's own sport when it has one, else the
  # coach's: with one choice it is filled in, with several it has to be given, with none it stays empty.
  # Empty means "not known" and goes with every sport (the Node API's src/training/sport.ts has the same
  # rule). Gyms never have a sport.
  module SessionSport
    module_function

    # The sports a session of this coach can be (nil = the owner).
    def choices(provider, coach_id)
      return [] if provider.kind == "gym"
      return provider.sports if provider.sports.any?

      members = provider.gym_users
      (coach_id ? members.find_by(id: coach_id) : members.find_by(is_owner: true))&.sports || []
    end

    # The sports a package can be: what anyone who coaches here teaches, in the fixed order.
    def package_choices(provider)
      return [] if provider.kind == "gym"
      return provider.sports if provider.sports.any?

      Sports::KEYS & provider.gym_users.coaching.pluck(:sports).flatten
    end

    # A sport as sent by an app: a known key, or nil when it wasn't given.
    def parse(raw)
      return nil if raw.nil? || raw == ""

      CoachApp::Input.invalid!(:sport) unless Sports::KEYS.include?(raw)
      raw
    end

    # The sport to save. `current` is the one it has now, kept when nothing was asked for. `required: false`
    # leaves an undecided one empty: for old times saved along with the one being edited.
    def pick(choices, asked, current: nil, required: true)
      raise ApiError.new(400, "sport not taught") if asked && choices.exclude?(asked)
      return asked if asked
      return choices.first if choices.size <= 1
      return current if choices.include?(current)
      return nil unless required

      raise ApiError.new(400, "sport required")
    end

    def for_session(provider, coach_id, asked, current: nil, required: true)
      provider.kind == "gym" ? nil : pick(choices(provider, coach_id), asked, current: current, required: required)
    end

    # PackageParams' attributes with the sport settled.
    def package_attrs(provider, attrs, package: nil)
      return attrs if provider.kind == "gym"

      attrs.merge(sport: pick(package_choices(provider), attrs[:sport], current: package&.sport))
    end

    def same?(one, other) = one.blank? || other.blank? || one == other

    # After a weekly time's sport was saved: its empty sessions follow, and booked ones that had none get it.
    # A booked session's known sport never changes: it is what the client chose. Sessions given to another
    # coach keep theirs.
    def apply_to_slots!(rule)
      return if rule.sport.nil?

      slots = rule.session_slots.upcoming.where(coach_id: rule.coach_id)
      slots.where(booked_count: 0).or(slots.where(sport: nil)).update_all(sport: rule.sport, updated_at: Time.current)
    end

    # Wraps a change of sports (the provider's or a coach's). Refused with a 409 and counts when it would drop
    # a sport clients have booked or hold a package of; otherwise the weekly times, empty sessions and packages
    # follow: kept while still taught, set when one choice is left, emptied (to choose again) when several are.
    def changing!(provider)
      result = nil
      Provider.transaction do
        SlotGenerator.lock_upcoming!(provider)
        before = stranded(provider)
        result = yield
        provider.reload
        sessions, packages = stranded(provider).zip(before).map { |now, was| now - was }
        raise ApiError.new(409, "sport in use", sessions: [ sessions, 0 ].max, packages: [ packages, 0 ].max) if sessions.positive? || packages.positive?

        follow!(provider)
      end
      result
    end

    # [booked upcoming sessions, packages clients still use] whose sport is no longer taught here.
    def stranded(provider)
      booked = provider.session_slots.upcoming.open.where("booked_count > 0").where.not(sport: nil)
      sessions = booked.distinct.pluck(:coach_id).sum do |coach_id|
        booked.where(coach_id: coach_id).where.not(sport: choices(provider, coach_id)).count
      end
      packages = Subscription.where(provider_id: provider.id, partner_type: "training", status: "active").where.not(sport: nil)
                             .where.not(provider_package_id: nil).where.not(sport: package_choices(provider))
                             .where("ends_at > ? AND sessions_used < sessions_total", Time.current).count
      [ sessions, packages ]
    end

    def follow!(provider)
      rules = provider.availability_rules
      slots = provider.session_slots.upcoming
      (rules.distinct.pluck(:coach_id) | slots.distinct.pluck(:coach_id)).each do |coach_id|
        taught = choices(provider, coach_id)
        retag!(rules.where(coach_id: coach_id), taught)
        retag!(slots.where(coach_id: coach_id, booked_count: 0), taught)
        slots.where(coach_id: coach_id, sport: nil).update_all(sport: taught.first, updated_at: Time.current) if taught.one?
      end
      retag!(provider.provider_packages.active.where.not(session_count: nil), package_choices(provider))
    end

    def retag!(scope, taught)
      only = taught.first if taught.one?
      scope.where(sport: nil).or(scope.where.not(sport: taught)).update_all(sport: only, updated_at: Time.current)
    end

    private_class_method :stranded, :follow!, :retag!
  end
end
