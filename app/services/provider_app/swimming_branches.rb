module ProviderApp
  # Whether an academy's branch is asked what its pool is like: somebody who works there teaches swimming.
  module SwimmingBranches
    def self.ids(provider)
      return [] unless provider.kind == "academy"

      swimmers = provider.gym_users.coaching.where(id: CoachSport.joins(:sport).where(sports: { key: "swimming" }).select(:gym_user_id))
      provider.branches.where(id: CoachBranch.where(gym_user_id: swimmers.select(:id)).select(:branch_id)).pluck(:id)
    end

    def self.ask?(provider, branch) = branch&.id.present? && ids(provider).include?(branch.id)
  end
end
