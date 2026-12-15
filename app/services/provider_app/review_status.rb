# Where a provider stands with review, and sending their profile in. A gym may submit only once
# its profile is complete (gender policy + working hours) and it has at least one active package.
# Who a trainer or academy session is for is set per session (audience), so gender policy is gym-only.
# Trainers and academies don't set gym-style open/close working hours — they publish bookable
# times through the availability grid (availability_rules) — so working_hours isn't required of them.
module ProviderApp
  module ReviewStatus
    def self.missing(provider)
      branch = provider.branch
      gaps = []
      gaps << "gender_policy" if provider.kind == "gym" && branch&.gender_policy.blank?
      gaps << "sports" unless Sports.complete?(provider)
      gaps << "working_hours" if provider.kind == "gym" && branch&.working_hours.blank?
      gaps << "package" unless provider.provider_packages.active.exists?
      gaps << "documents" if (required_documents(provider) - provider.documents.pluck(:kind)).any?
      gaps << "area" if provider.kind != "gym" && !provider.branches.active.where.not(area: nil).exists?
      if provider.kind != "gym" && !provider.availability_rules.where(published: true, branch_id: provider.branches.active.select(:id)).exists?
        gaps << "schedule"
      end
      gaps << "package_fit" if ProviderApp::PackageFit.any_none?(provider)
      gaps
    end

    # A private coach shows a coaching certification; an academy its commercial registration. Gyms send none.
    def self.required_documents(provider)
      return [] if provider.kind == "gym"

      [ "id_front", "id_back", provider.kind == "academy" ? "commercial_registration" : "certification" ]
    end
  end
end
