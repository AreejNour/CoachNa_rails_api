module ProviderApp
  # What deleting the account would do, for the app to show before the coach confirms, and while a deletion waits.
  # `deleteOn`: the day the account goes; nil when it goes at once (nothing left, or an academy coach, whose flow is unchanged).
  class DeletionPreviewDto
    def initialize(account, plan) = (@account, @plan = account, plan)

    def as_json(*)
      waits = @account.owner? && !@plan.date.nil?
      { deleteOn: (@plan.date.in_time_zone(ScheduleTime::ZONE).to_date.iso8601 if waits), requested: !@account.provider.deletion_requested_at.nil?,
        clients: waits ? @plan.clients : 0, sessions: waits ? @plan.sessions : 0 }
    end
  end
end
