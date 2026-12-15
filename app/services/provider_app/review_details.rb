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
      coaching = academy ? provider.gym_users.coaching.order(is_owner: :desc, created_at: :asc).to_a : []
      uploaded = provider.documents.pluck(:kind)

      {
        missingDocuments: ReviewStatus.required_documents(provider) - uploaded,
        coachesWithoutSport: provider.sports.empty? ? people(coaching.select { _1.sports.empty? }) : [],
        coachesWithoutSessions: people(without_sessions(coaching, rules.distinct.pluck(:coach_id))),
        packagesNotFitting: PackageFit.not_fitting(provider).map(&:name),
        branchId: branches.first&.id,
        summary: {
          sports: Sports::KEYS & (provider.sports + (provider.sports.empty? ? coaching.flat_map(&:sports) : [])),
          branches: branches.map(&:name),
          weeklySessions: rules.count,
          packages: provider.provider_packages.active.count,
          documents: (ReviewStatus.required_documents(provider) & uploaded).size
        }
      }
    end

    # The owner's times may carry no coach.
    def without_sessions(coaching, coach_ids)
      coaching.reject { |member| coach_ids.include?(member.id) || (member.is_owner && coach_ids.include?(nil)) }
    end

    def people(members) = members.map { { id: _1.id, name: _1.name, isOwner: _1.is_owner } }

    private_class_method :without_sessions, :people
  end
end
