module ProviderApp
  # What exactly stands between a private coach or academy and sending their profile, and a short summary of
  # what they have. ReviewStatus says which steps are open; this says why. Gyms have no details (nil).
  module ReviewDetails
    module_function

    def call(provider)
      return nil if provider.kind == "gym"

      branches = provider.branches.active.order(:created_at, :id).to_a
      rules = provider.availability_rules.where(published: true, branch_id: branches.map(&:id))
      academy = provider.kind == "academy"
      coaching = academy ? provider.gym_users.coaching.includes(coach_sports: :sport).order(is_owner: :desc, created_at: :asc).to_a : []
      # The place's own (a private coach's one sport) and, at an academy, what its coaches teach (sports table design, rule 1).
      sports = (provider.provider_sports.includes(:sport).map(&:sport) + coaching.flat_map { _1.coach_sports.map(&:sport) }).uniq
      uploaded = provider.documents.pluck(:kind)

      {
        missingDocuments: ReviewStatus.required_documents(provider) - uploaded,
        # A3: each sport whose one set of coach documents nobody has uploaded in full ("upload your cards, or one coach's").
        missingSportDocuments: ReviewStatus.missing_sport_documents(provider).map do |sport, documents|
          { sportId: sport.id, sport: sport.key, documents: documents.map { { id: _1.id, name: { en: _1.name_en, ar: _1.name_ar } } } }
        end,
        coachesWithoutSport: people(coaching.select { _1.coach_sports.empty? }),
        coachesWithoutSessions: people(without_sessions(provider, coaching, rules.distinct.pluck(:coach_id))),
        packagesNotFitting: PackageFit.not_fitting(provider).map(&:name),
        branchId: branches.first&.id,
        summary: {
          sports: sports.sort_by(&:position).map(&:key),
          branches: branches.map(&:name),
          weeklySessions: rules.count,
          packages: provider.provider_packages.active.count,
          documents: (ReviewStatus.required_documents(provider) & uploaded).size
        }
      }
    end

    # A private coach's times may carry no coach; an academy's with none are nobody's yet (A4).
    def without_sessions(provider, coaching, coach_ids)
      coaching.reject { |member| coach_ids.include?(member.id) || (member.is_owner && provider.kind != "academy" && coach_ids.include?(nil)) }
    end

    def people(members) = members.map { { id: _1.id, name: _1.name, isOwner: _1.is_owner } }

    private_class_method :without_sessions, :people
  end
end
