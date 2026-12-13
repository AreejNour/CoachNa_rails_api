module Admin
  # What still keeps an approved private coach or academy out of the client app. Mirrors the client
  # listing in coaches_api (src/training/training.service.ts, "Only bookable providers"): an active
  # branch, a weekly slot published on an active branch, and an active session package. Keep in step.
  module ProviderGoLive
    def self.missing(provider)
      active_branches = provider.branches.where(status: "active")
      gaps = []
      gaps << "branch" unless active_branches.exists?
      gaps << "package" unless provider.provider_packages.active.where.not(session_count: nil).exists?
      gaps << "schedule" unless provider.availability_rules.where(published: true, branch_id: active_branches.select(:id)).exists?
      gaps << "package_fit" if ProviderApp::PackageFit.any_none?(provider)
      gaps
    end
  end
end
