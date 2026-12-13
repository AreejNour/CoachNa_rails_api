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
      if provider.kind != "gym"
        kinds = provider.documents.pluck(:kind)
        # A private coach shows a coaching certification; an academy its commercial registration.
        proof = provider.kind == "academy" ? "commercial_registration" : "certification"
        unless kinds.include?("id_front") && kinds.include?("id_back") && kinds.include?(proof)
          gaps << "documents"
        end
      end
      gaps << "area" if provider.kind != "gym" && !provider.branches.active.where.not(area: nil).exists?
      if provider.kind != "gym" && !provider.availability_rules.where(published: true, branch_id: provider.branches.active.select(:id)).exists?
        gaps << "schedule"
      end
      gaps << "package_fit" if ProviderApp::PackageFit.any_none?(provider)
      gaps
    end
  end
end
