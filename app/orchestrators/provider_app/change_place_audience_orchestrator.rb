module ProviderApp
  # A private coach or academy changes the session types it offers (from the coach app or the admin panel). With fewer than all
  # four, its weekly times of a removed type take the first one offered and their sessions are made again; the place's other
  # sessions ahead follow, and those somebody holds take nobody new. Everything is saved or nothing is. The callers check who may
  # do it and read the list (ProviderAudience.parse).
  class ChangePlaceAudienceOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = SaveWeeklyTimesOrchestrator::SOMEONE_ELSE_SAVED

    def self.call(...) = new(...).call

    # `provider`: the Provider, which keeps the new list afterwards, as `update!` left it. `audiences`: the new list, in the order
    # of Provider::AUDIENCES.
    def initialize(provider:, audiences:) = (@provider, @audiences = provider, audiences)

    # Reads again when something changed between the read and the save. Each try is its own savepoint, so a try that stopped
    # half way leaves nothing behind in the caller's transaction.
    def call
      attempts = 0
      begin
        attempts += 1
        ActiveRecord::Base.transaction(requires_new: true) { change }
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "schedule changed, try again") if attempts == ATTEMPTS

        retry
      end
      @provider.audiences = @audiences
      @provider.clear_attribute_changes(%w[audiences audience])
      @provider
    end

    private

    def change
      # Load
      now = Time.current
      context = PlaceAudienceContext.load(provider_id: @provider.id, audiences: @audiences, now: now) || raise(ApiError.new(404, "not found"))
      week = WeeklyTimesDto.new(context.week, provider: Place.new(id: @provider.id, kind: @provider.kind, audiences: @audiences), user: nil)

      # Decide
      rewrite = @audiences.size < Provider::AUDIENCES.size
      times = WeeklyTimeService.new(week).retype(@audiences) if rewrite
      sessions = SessionService.new(week).follow(times.steps) if rewrite

      # Save
      last_look = { provider_id: @provider.id, audiences: @audiences, loaded_ids: week.sessions.map(&:id), now: now } if rewrite
      PlaceAudienceWriter.save!(place: (place_row(context, now) if changed?), rows: (WeeklyTimesMapper.call(week, times, sessions) if rewrite), last_look: last_look)
    end

    # What the services read of the place: its new list. A Provider would be the row as it was.
    Place = Data.define(:id, :kind, :audiences)

    # `update!` saved the list only when it differed, with `audience` following it.
    def changed? = @provider.audiences != @audiences

    def place_row(context, now)
      { id: @provider.id, version: context.version, audiences: @audiences, audience: @audiences.one? ? @audiences.first : "mixed", now: now }
    end
  end
end
