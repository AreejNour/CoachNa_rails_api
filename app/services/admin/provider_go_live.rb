module Admin
  # What still keeps an approved private coach or academy out of the client app. Mirrors the client
  # listing in coaches_api (src/training/training.service.ts, "Only bookable providers"): an active
  # branch, a weekly slot published on an active branch, an active session package and, at an academy, a coach of one
  # of those slots who takes clients (approved, with the documents their sport asks for). Keep in step.
  module ProviderGoLive
    def self.missing(provider)
      active_branches = provider.branches.where(status: "active")
      gaps = []
      gaps << "branch" unless active_branches.exists?
      gaps << "package" unless provider.provider_packages.active.where.not(session_count: nil).exists?
      rules = provider.availability_rules.where(published: true, branch_id: active_branches.select(:id))
      if rules.none? then gaps << "schedule"
      elsif rules.where("coach_takes_clients(provider_id, coach_id, sport_id)").none? then gaps << "coach"
      end
      gaps
    end
  end
end
