module ProviderApp
  # A4: the request to choose who an academy's timetable belongs to: `scheduleBy` is "coach", "branch" or "academy".
  class ScheduleByInputValidator
    CHOICES = %w[coach branch academy].freeze
    Input = Data.define(:schedule_by)

    def self.call!(params)
      value = params[:scheduleBy]
      raise ApiError.new(400, "validation failed") unless value.is_a?(String) && CHOICES.include?(value)

      Input.new(schedule_by: value)
    end
  end
end
