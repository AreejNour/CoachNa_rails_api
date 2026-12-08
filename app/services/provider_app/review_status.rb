# Where a provider stands with review, and sending their profile in. A gym may submit only once
# its profile is complete (gender policy + working hours) and it has at least one active package.
# Trainers and academies don't set gym-style open/close working hours — they publish bookable
# times through the availability grid (availability_rules) — so working_hours isn't required of them.
module ProviderApp
  module ReviewStatus
    def self.missing(provider)
      branch = provider.branch
      gaps = []
      gaps << "gender_policy" if branch&.gender_policy.blank?
      gaps << "working_hours" if provider.kind == "gym" && branch&.working_hours.blank?
      gaps << "package" unless provider.provider_packages.active.exists?
      if provider.kind != "gym"
        kinds = provider.documents.pluck(:kind)
        unless kinds.include?("id_front") && kinds.include?("id_back") && kinds.include?("certification")
          gaps << "documents"
        end
      end
      gaps
    end
  end
end
