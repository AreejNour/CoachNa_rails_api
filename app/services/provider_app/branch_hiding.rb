# Locks (A4 review fixes 1 and 2, approved by the owner 2026-12-24): hide and open take the upcoming sessions, then the academy
# row FOR NO KEY UPDATE, then read the branches in later statements; a deadlock or serialization failure is tried again, 3 times, then 409.
module ProviderApp
  # Hiding a private coach's or academy's branch, from their app or the admin panel. A hidden branch takes no
  # bookings: its weekly times stop and their future sessions with nobody in them go. Booked ones stay, and take
  # nobody new. Opening it again doesn't start the weekly times (A4: except an academy-wide timetable's, which it gets again).
  module BranchHiding
    # Returns whether a weekly time was stopped. Raises a 409 for the only open branch.
    def self.hide!(provider, branch)
      retrying_deadlocks { hide_once!(provider, branch) }
    end

    def self.hide_once!(provider, branch)
      Branch.transaction do
        SlotGenerator.lock_upcoming!(provider)
        # Serialises two hides. NO KEY: the Node job that adds weekly sessions refers to the provider while it holds
        # a weekly time, and a full lock here could deadlock with it.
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
    private_class_method :hide_once!

    # A hidden branch gets no new times or sessions (a second phone may still show it). Gyms as before.
    def self.require_open!(provider, branch)
      raise ApiError.new(409, "branch is hidden") if provider.kind != "gym" && branch&.status == "hidden"
    end

    # A4: at an academy timetabled per academy, the branch gets the academy-wide times again (FillBranchTimetableOrchestrator,
    # which needs the academy's row locked first).
    # A4 review fix 2 (approved by the owner 2026-12-24): the upcoming sessions first, then the academy row, the order hide! and
    # the academy-wide save take them in, so none of them waits for another forever.
    def self.open!(provider, branch)
      BranchParams.check_unique_name!(provider, branch.name, except: branch)
      retrying_deadlocks do
        Branch.transaction do
          SlotGenerator.lock_upcoming!(provider)
          FillBranchTimetableOrchestrator.lock_place!(provider)
          branch.update!(status: "active")
          CoachBranches.assign_only!(provider)
          FillBranchTimetableOrchestrator.call(provider: provider, branch: branch)
        end
      end
    end

    ATTEMPTS = 3

    # A4 review fix 2: PostgreSQL may still end one of two crossing transactions as a deadlock: try again, at most 3 times,
    # then 409 (never a 500), as the weekly-times save does with Changed.
    def self.retrying_deadlocks
      attempts = 0
      begin
        attempts += 1
        yield
      rescue ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure
        raise ApiError.new(409, "someone else saved at the same time, try again") if attempts >= ATTEMPTS

        retry
      end
    end
    private_class_method :retrying_deadlocks
  end
end
