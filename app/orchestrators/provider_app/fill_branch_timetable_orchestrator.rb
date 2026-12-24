# Lock (A4-Q2 option 2, approved by the owner 2026-12-23): branch create and reopen take the academy's own row FOR NO KEY UPDATE
# (lock_place!) before the branch is added or opened, in the same transaction as this fill, as the academy-wide save does
# (WeeklyTimesWriter#lock_place): a branch added while times are saved waits for that save and then gets every time, or the save
# sees the new branch and reads again. Query shape: WeeklyTimesContext.load_academy (read shape C, approved 2026-12-23).
module ProviderApp
  # A4 Task 6: a branch added, or opened again, at an academy timetabled per academy gets every academy-wide time: a new copy,
  # or its own stopped copy brought up to date and started again, with sessions from the next start on (never in the past).
  # Any other place: nothing (as today). Runs inside the caller's transaction, after lock_place!.
  class FillBranchTimetableOrchestrator
    # Before the branch is created or opened.
    def self.lock_place!(provider) = Provider.where(id: provider.id).lock("FOR NO KEY UPDATE").pick(:id)

    def self.call(provider:, branch:, now: Time.current)
      return unless provider.kind == "academy" && provider.schedule_by == "academy"

      # Load
      context = WeeklyTimesContext.load_academy(provider_id: provider.id, user_id: nil, time_ids: [], whole_week: false, now: now, branch_id: branch.id)
      academy = WeeklyTimesDto.new(context, provider: provider, user: nil)

      # Decide
      times = AcademyTimetableService.new(academy).copies_for(branch.id)
      return if times.steps.empty?

      sessions = SessionService.new(academy).follow(times.steps)

      # Save
      WeeklyTimesWriter.save!(WeeklyTimesMapper.call(academy, times, sessions))
    end
  end
end
