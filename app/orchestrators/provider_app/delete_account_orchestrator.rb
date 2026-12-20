module ProviderApp
  # A private coach, an academy owner or an academy coach deletes their own account. The person is marked deleted and
  # what reaches them is erased; an owner takes the whole place with them. Everything is saved or nothing is.
  class DeleteAccountOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ DeleteAccountWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    # `people`: how many accounts went (more than one when an owner takes the academy).
    Result = Data.define(:people, :place_deleted, :refunds)

    def self.call(...) = new(...).call

    def initialize(user:, input:) = (@user, @input = user, input)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        delete
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "account changed, try again") if attempts == ATTEMPTS

        retry
      end
    end

    private

    def delete
      # Load
      context = DeleteAccountContext.load(user_id: @user.id, now: Time.current)
      account = context && DeleteAccountDto.new(context)

      # Decide
      DeleteAccountRulesValidator.call!(account, @input)
      erase = AccountService.new(account).erase
      stopped = WeeklyTimeService.new(account).stop
      clear = SessionService.new(account).clear_ahead(stopped: stopped)
      packages = PackageService.new(account).after_delete

      # Save
      DeleteAccountWriter.save!(DeleteAccountMapper.call(account, erase: erase, stopped: stopped, clear: clear, packages: packages))

      Result.new(people: erase.people.size, place_deleted: !erase.place.nil?, refunds: packages.payments.size)
    end
  end
end
