module ProviderApp
  # The sport (`sport_id`) of weekly times, sessions and packages. Whose sports count (sports table design, rule 1): a
  # private coach's one sport (`provider_sports`); at an academy, the coach's own (`coach_sports`; no coach = the owner),
  # and for packages the sports its coaches teach. The academy's own list is only what clients browse by. With one
  # choice it is filled in, with several it has to be given, with none it stays empty. Empty means "not known" and goes
  # with every sport (the Node API's src/training/sport.ts has the same rule). Gyms never have a sport.
  #
  # Lock: saving an academy's list and saving a coach's sports both run inside `changing!`, which locks the place's
  # upcoming sessions, so an owner removing padel and someone giving padel to a coach can't both succeed.
  # Approved 2026-12-21 (D5). Then the place's row too (FOR NO KEY UPDATE, as BranchHiding), approved 2026-12-22.
  # Queries: `changing!` keeps today's per-coach queries in `stranded` and `follow!`. Approved 2026-12-21 (D6).
  module SessionSport
    module_function

    # The ids of the sports a session of this coach can be (nil = the owner), in position order. One query.
    def choices(provider, coach_id)
      case provider.kind
      when "trainer" then provider.sport_ids
      when "academy"
        member = provider.gym_users.where(coach_id ? { id: coach_id } : { is_owner: true }).select(:id)
        CoachSport.joins(:sport).where(gym_user_id: member).order("sports.position").pluck(:sport_id)
      else []
      end
    end

    # The ids of the sports a package can be: a private coach's one sport; at an academy, what anyone who coaches here
    # teaches (so no package is sold for a sport nobody teaches), in position order. One query.
    def package_choices(provider)
      case provider.kind
      when "trainer" then provider.sport_ids
      when "academy"
        taught = CoachSport.where(gym_user_id: provider.gym_users.coaching.select(:id)).select(:sport_id)
        Sport.where(id: taught).ordered.pluck(:id)
      else []
      end
    end

    # A sport as sent by an app: the id of a known key, or nil when it wasn't given. An unknown key is a 400.
    def parse(raw)
      return nil if raw.nil? || raw == ""

      CoachApp::Input.field(:sport) { Sports.id_of!(raw) }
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

    # PackageParams' attributes with the sport (`sport_id`) settled.
    def package_attrs(provider, attrs, package: nil)
      return attrs if provider.kind == "gym"

      attrs.merge(sport_id: pick(package_choices(provider), attrs[:sport_id], current: package&.sport_id))
    end

    def same?(one, other) = one.blank? || other.blank? || one == other

    # After a weekly time's sport was saved: its empty sessions follow, and booked ones that had none get it.
    # A booked session's known sport never changes: it is what the client chose. Sessions given to another
    # coach keep theirs.
    def apply_to_slots!(rule)
      return if rule.sport_id.nil?

      slots = rule.session_slots.upcoming.where(coach_id: rule.coach_id)
      slots.where(booked_count: 0).or(slots.where(sport_id: nil)).update_all(sport_id: rule.sport_id, updated_at: Time.current)
    end

    # Wraps a change of sports (the private coach's, the academy's list or a coach's). Refused with a 409 and counts when
    # it would drop a sport clients have booked or hold a package of; otherwise the weekly times, empty sessions and
    # packages follow: kept while still taught, set when one choice is left, emptied (to choose again) when several are.
    # The block runs after the lock (D5 above), so checks it makes against the academy's list and its coaches hold.
    # `leaving`: a coach being removed; their own sessions are closed by the removal itself, so they are not counted.
    def changing!(provider, leaving: nil)
      result = nil
      Provider.transaction do
        SlotGenerator.lock_upcoming!(provider)
        # Locks: upcoming sessions, then the place's row (FOR NO KEY UPDATE) so a sports save at a place with no sessions is serialised. Approved 2026-12-22.
        provider.lock!("FOR NO KEY UPDATE")
        before = stranded(provider, leaving)
        result = yield
        provider.reload
        sessions, packages = stranded(provider, leaving).zip(before).map { |now, was| now - was }
        raise ApiError.new(409, "sport in use", sessions: [ sessions, 0 ].max, packages: [ packages, 0 ].max) if sessions.positive? || packages.positive?

        follow!(provider)
      end
      result
    end

    # Saves a private coach's one sport or an academy's list (ids). An academy can't drop a sport one of its coaching members
    # teaches: 409 "sport taught" with their names. Otherwise the usual "sport in use" check (`changing!`).
    def save_list!(provider, ids)
      changing!(provider) do
        removed = provider.kind == "academy" ? provider.sport_ids - ids : []
        if removed.any?
          names = provider.gym_users.coaching.where(id: CoachSport.where(sport_id: removed).select(:gym_user_id)).order(:name).pluck(:name)
          raise ApiError.new(409, "sport taught", coaches: names) if names.any?
        end
        provider.sport_ids = ids
      end
    end

    # TEMPORARY until sports step 3 (docs/temporary-code-to-remove.md): a coach given a sport the academy's list lacks
    # adds it to the list, instead of being refused. Call inside `changing!`. One query to read, one to add.
    def add_to_list!(provider, ids)
      return unless provider.kind == "academy"

      missing = ids - provider.sport_ids
      now = Time.current
      ProviderSport.insert_all(missing.map { |sport_id| { provider_id: provider.id, sport_id: sport_id, created_at: now } }) if missing.any?
    end

    # [booked upcoming sessions, packages clients still use] whose sport is no longer taught here.
    def stranded(provider, leaving = nil)
      booked = provider.session_slots.upcoming.open.where("booked_count > 0").where.not(sport_id: nil)
      booked = booked.where("session_slots.coach_id IS DISTINCT FROM ?", leaving) if leaving
      sessions = booked.distinct.pluck(:coach_id).sum do |coach_id|
        booked.where(coach_id: coach_id).where.not(sport_id: choices(provider, coach_id)).count
      end
      packages = Subscription.where(provider_id: provider.id, partner_type: "training", status: "active").where.not(sport_id: nil)
                             .where.not(provider_package_id: nil).where.not(sport_id: package_choices(provider))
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
        slots.where(coach_id: coach_id, sport_id: nil).update_all(sport_id: taught.first, updated_at: Time.current) if taught.one?
      end
      retag!(provider.provider_packages.active.where.not(session_count: nil), package_choices(provider))
    end

    def retag!(scope, taught)
      only = taught.first if taught.one?
      scope.where(sport_id: nil).or(scope.where.not(sport_id: taught)).update_all(sport_id: only, updated_at: Time.current)
    end

    private_class_method :stranded, :follow!, :retag!
  end
end
