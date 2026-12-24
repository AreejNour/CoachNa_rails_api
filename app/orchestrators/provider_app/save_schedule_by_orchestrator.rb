module ProviderApp
  # A4: an academy chooses who its timetable belongs to (per coach, per branch, per academy). The owner's route and the admin's.
  class SaveScheduleByOrchestrator
    ATTEMPTS = 3

    # `input`: from ScheduleByInputValidator.
    def self.call(provider_id:, input:)
      attempts = 0
      begin
        attempts += 1
        # Load
        loaded = ScheduleByContext.load(provider_id: provider_id)
        # Decide
        ScheduleByRulesValidator.call!(loaded)
        # Save
        ScheduleByWriter.save!(provider_id: provider_id, version: loaded.version, schedule_by: input.schedule_by)
      rescue ScheduleByWriter::Changed
        raise ApiError.new(409, "changed, try again") if attempts == ATTEMPTS

        retry
      end
    end
  end
end
