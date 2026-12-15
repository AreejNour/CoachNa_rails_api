module ProviderApp
  # Hiding a private coach's or academy's branch, from their app or the admin panel. A hidden branch takes no
  # bookings: its weekly times stop and their future sessions with nobody in them go. Booked ones stay, and take
  # nobody new. Opening it again doesn't start the weekly times.
  module BranchHiding
    # Returns whether a weekly time was stopped. Raises a 409 for the only open branch.
    def self.hide!(provider, branch)
      Branch.transaction do
        SlotGenerator.lock_upcoming!(provider)
        # Serialises two hides. NO KEY: the Node job that adds weekly sessions refers to the provider while it holds
        # a weekly time, and a full lock here could deadlock with it (as in WeekSave).
        provider.lock!("FOR NO KEY UPDATE")
        raise ApiError.new(409, "cannot hide the only active branch") if provider.branches.active.where.not(id: branch.id).none?

        branch.update!(status: "hidden")
        CoachBranches.assign_only!(provider)
        rules = provider.availability_rules.where(branch_id: branch.id)
        stopped = rules.where(published: true).exists?
        SlotGenerator.stop!(rules)
        # And its sessions on single dates: an empty one goes, a booked one takes nobody new.
        SlotGenerator.retire!(provider.session_slots.upcoming.open.where(branch_id: branch.id))
        stopped
      end
    end

    # A hidden branch gets no new times or sessions (a second phone may still show it). Gyms as before.
    def self.require_open!(provider, branch)
      raise ApiError.new(409, "branch is hidden") if provider.kind != "gym" && branch&.status == "hidden"
    end

    def self.open!(provider, branch)
      BranchParams.check_unique_name!(provider, branch.name, except: branch)
      Branch.transaction do
        branch.update!(status: "active")
        CoachBranches.assign_only!(provider)
      end
    end
  end
end
