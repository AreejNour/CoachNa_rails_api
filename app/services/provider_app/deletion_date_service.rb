module ProviderApp
  # When a private coach's or academy owner's account can be deleted (DeleteAccountDto): once nothing clients paid for is left.
  # That is the later of the end of the last session someone holds and the last day of a package that still has sessions to
  # book. Worked out again on each read, so a refund that ends a package, or a cancelled session, brings it closer.
  class DeletionDateService
    # `date`: nil when nothing is left, so the account can go now. `clients`: who still holds a package with sessions left or a
    # booked seat ahead. `sessions`: sessions ahead someone holds. `waiting`: the packages with sessions left.
    Plan = Data.define(:date, :clients, :sessions, :waiting)

    def initialize(account) = @account = account

    def call
      taken = @account.taken_sessions
      waiting = @account.packages.select(&:sessions_left)
      clients = (waiting.map(&:client_id) + @account.seats.map(&:client_id)).uniq.size
      Plan.new(date: (taken.map(&:ends_at) + waiting.map(&:ends_at)).max, clients: clients, sessions: taken.size, waiting: waiting)
    end
  end
end
