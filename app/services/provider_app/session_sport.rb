module ProviderApp
  # The sport (`sport_id`) of weekly times, sessions and packages. Whose sports count (sports table design, rule 1): a
  # private coach's one sport (`provider_sports`); at an academy, the coach's own (`coach_sports`; no coach = what anyone coaching here teaches, A4),
  # and for packages the sports its coaches teach. The academy's own list is only what clients browse by. With one
  # choice it is filled in, with several it has to be given; someone with none can't be given times or sessions. Every
  # weekly time, session and package has a sport, and matching is exact (the Node API's src/training/sport.ts too).
  #
  # Lock: saving an academy's list and saving a coach's sports both run inside `changing!`, which locks the place's
  # upcoming sessions, so an owner removing padel and someone giving padel to a coach can't both succeed.
  # Approved 2026-12-21 (D5). Then the place's row too (FOR NO KEY UPDATE, as BranchHiding), approved 2026-12-22.
  # Queries: `changing!` keeps today's per-coach queries in `stranded` and `follow!`. Approved 2026-12-21 (D6).
  module SessionSport
    module_function

    # The ids of the sports a session of this coach can be, in position order. One query. At an academy no coach (nil) is nobody yet
    # (A4: the academy will choose): what anyone who coaches here teaches, as a package.
    def choices(provider, coach_id)
      case provider.kind
      when "trainer" then provider.sport_ids
      when "academy"
        return package_choices(provider) if coach_id.nil?

        member = provider.gym_users.where(id: coach_id).select(:id)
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

    # The sport to save: the one asked for; else the only choice; else `current` (the one it has now) while still a
    # choice; else 400 "sport required" (also for someone with no sport at all).
    def pick(choices, asked, current: nil)
      raise ApiError.new(400, "sport not taught") if asked && choices.exclude?(asked)
      return asked if asked
      return choices.first if choices.one?
      return current if current && choices.include?(current)

      raise ApiError.new(400, "sport required")
    end

    def for_session(provider, coach_id, asked, current: nil)
      provider.kind == "gym" ? nil : pick(choices(provider, coach_id), asked, current: current)
    end

    # PackageParams' attributes with the sport (`sport_id`) settled.
    def package_attrs(provider, attrs, package: nil)
      return attrs if provider.kind == "gym"

      attrs.merge(sport_id: pick(package_choices(provider), attrs[:sport_id], current: package&.sport_id))
    end

    def same?(one, other) = one.present? && one == other

    # After a weekly time's sport was saved: its empty sessions follow. A booked session's sport never changes: it is what
    # the client chose. Sessions given to another coach keep theirs.
    def apply_to_slots!(rule)
      slots = rule.session_slots.upcoming.where(coach_id: rule.coach_id)
      slots.where(booked_count: 0).update_all(sport_id: rule.sport_id, updated_at: Time.current)
    end

    # Wraps a change of sports (the private coach's, the academy's list or a coach's). Refused with a 409 and counts when
    # it would drop a sport clients have booked or hold a package of; otherwise the weekly times, empty sessions and
    # packages follow: weekly times and empty sessions keep a sport still taught, else take the first one left by position;
    # catalog packages of a sport nobody teaches any more are hidden.
    # The block runs after the lock (D5 above), so checks it makes against the academy's list and its coaches hold.
    # `leaving`: a coach being removed; their own sessions are closed by the removal itself, so they are not counted.
    # A3: an academy's saved documents mark is refreshed last (the list's rows were re-inserted with it false; a coach's sports,
    # coaching flag or fresh start change who holds a set): Task 3 paths 5-7 (AcademyCoaches add!/update!) and 10 (save_list!).
    # Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23.
    def changing!(provider, leaving: nil)
      result = nil
      Provider.transaction do
        SlotGenerator.lock_upcoming!(provider)
        # Locks: upcoming sessions, then the place's row (FOR NO KEY UPDATE) so a sports save at a place with no sessions is serialised. Approved 2026-12-22.
        provider.lock!("FOR NO KEY UPDATE")
        before = stranded(provider, leaving)
        owner_coached = provider.coaches_hidden? && OwnerDocumentSetContext.owner_coaches?(provider_id: provider.id)
        result = yield
        provider.reload
        # Owner's decision 2026-12-23: while coaches are hidden the owner can't stop coaching (AcademyCoaches.update!).
        if owner_coached && !OwnerDocumentSetContext.owner_coaches?(provider_id: provider.id)
          CoachVisibilityRulesValidator.owner_must_coach!
        end
        sessions, packages = stranded(provider, leaving).zip(before).map { |now, was| now - was }
        raise ApiError.new(409, "sport in use", sessions: [ sessions, 0 ].max, packages: [ packages, 0 ].max) if sessions.positive? || packages.positive?

        follow!(provider)
        DocumentsMark.refresh!(provider_id: provider.id) if provider.kind == "academy"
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
        # A1 + A3: while coaches are hidden the owner holds every set, so an added sport needs the owner's own (409).
        added = ids - provider.sport_ids
        if provider.coaches_hidden? && added.any?
          CoachVisibilityRulesValidator.call!(OwnerDocumentSetContext.missing_sports(provider_id: provider.id, sport_ids: added),
                                              owner_coaches: OwnerDocumentSetContext.owner_coaches?(provider_id: provider.id))
        end
        provider.sport_ids = ids
      end
    end

    # An academy coach teaches only sports from the academy's list: anything else is a 400 "sport not in academy".
    # Call inside `changing!`, so the list can't change before the coach's sports are saved. One query.
    def within_list!(provider, ids)
      return unless provider.kind == "academy"
      return if (ids - provider.sport_ids).empty?

      raise ApiError.new(400, "sport not in academy")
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
      end
      hide_untaught!(provider.provider_packages.active.where.not(session_count: nil), package_choices(provider))
    end

    # Catalog packages of a sport nobody here teaches any more are hidden from sale (owner, 2026-12-23); their sport stays.
    def hide_untaught!(scope, taught)
      scope.where.not(sport_id: taught).update_all(archived_at: Time.current, updated_at: Time.current)
    end

    # Rows of a sport no longer taught take the first one left by position. Nothing left (a coach being removed): unchanged.
    def retag!(scope, taught)
      return if taught.empty?

      scope.where.not(sport_id: taught).update_all(sport_id: taught.first, updated_at: Time.current)
    end

    private_class_method :stranded, :follow!, :retag!, :hide_untaught!
  end
end
