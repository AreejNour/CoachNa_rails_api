module ProviderApp
  # The answer to the app. Deleted: the app signs out. Waiting (`deleted: false`): the coach stays signed in and the app shows
  # the day the account goes.
  class DeleteAccountResponseDto
    def initialize(result) = @result = result

    def as_json(*)
      return { deleted: true, people: @result.people, placeDeleted: @result.place_deleted } if @result.delete_on.nil?

      { deleted: false, scheduled: true, deleteOn: @result.delete_on.in_time_zone(ScheduleTime::ZONE).to_date.iso8601 }
    end
  end
end
