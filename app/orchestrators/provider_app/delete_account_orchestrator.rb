module ProviderApp
  # A private coach, an academy owner or an academy coach deletes their own account. The person is marked deleted and
  # what reaches them is erased; an owner takes the whole place with them. Everything is saved or nothing is.
  # An owner or private coach whose clients still have sessions they paid for isn't deleted yet: the place is hidden from new
  # clients and FinishDeletionsOrchestrator deletes it once nothing is left (DeletionDateService).
  class DeleteAccountOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ DeleteAccountWriter::Changed, DeletionRequestWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    # `people`: how many accounts went (more than one when an owner takes the academy). `delete_on`: set when it waits.
    Result = Data.define(:people, :place_deleted, :refunds, :delete_on)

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
      now = Time.current
      context = DeleteAccountContext.load(user_id: @user.id, now: now)
      account = context && DeleteAccountDto.new(context)

      # Decide
      plan = account && DeletionDateService.new(account).call
      DeleteAccountRulesValidator.call!(account, @input, plan)
      return wait(account, plan, now) if account.owner? && plan.date

      erase = AccountService.new(account).erase
      stopped = WeeklyTimeService.new(account).stop
      clear = SessionService.new(account).clear_ahead(stopped: stopped)
      packages = PackageService.new(account).after_delete

      # Save
      DeleteAccountWriter.save!(DeleteAccountMapper.call(account, erase: erase, stopped: stopped, clear: clear, packages: packages))

      Result.new(people: erase.people.size, place_deleted: !erase.place.nil?, refunds: packages.payments.size, delete_on: nil)
    end

    # Asked again while it already waits: nothing more to save.
    def wait(account, plan, now)
      provider = account.provider
      DeletionRequestWriter.request!(provider_id: provider.id, version: account.version(provider.id), now: now) if provider.deletion_requested_at.nil?
      Result.new(people: 0, place_deleted: false, refunds: 0, delete_on: plan.date)
    end
  end
end
