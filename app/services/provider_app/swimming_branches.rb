module ProviderApp
  # Whether an academy's branch is asked what its pool is like: somebody who works there teaches swimming.
  module SwimmingBranches
    def self.ids(provider)
      return [] unless provider.kind == "academy"

      swimmers = provider.sports.include?("swimming") ? provider.gym_users.coaching : provider.gym_users.coaching.where("sports @> ?::jsonb", [ "swimming" ].to_json)
      provider.branches.where(id: CoachBranch.where(gym_user_id: swimmers.select(:id)).select(:branch_id)).pluck(:id)
    end

    def self.ask?(provider, branch) = branch&.id.present? && ids(provider).include?(branch.id)
  end
end
