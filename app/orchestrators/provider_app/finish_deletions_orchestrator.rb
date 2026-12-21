module ProviderApp
  # Once an hour (the Node worker asks, Internal::DeletionsController): deletes the accounts whose owner asked to and whose
  # clients have nothing left, through DeleteAccountOrchestrator as if they had asked now. One place failing doesn't stop the
  # others. Each deletion is its own read and transaction, as when a coach deletes from the app.
  class FinishDeletionsOrchestrator
    Owner = Data.define(:id)
    Result = Data.define(:deleted, :waiting, :failed)

    def self.call = new.call

    def call
      deleted = waiting = failed = 0
      DueDeletionsContext.load.each do |owner_id|
        DeleteAccountOrchestrator.call(user: Owner.new(id: owner_id), input: DeleteAccountInputValidator::SYSTEM)
        deleted += 1
      rescue DeleteAccountRulesValidator::NotDue
        waiting += 1
      rescue StandardError => error
        failed += 1
        Rails.error.report(error, handled: true, context: { owner_id: owner_id })
      end
      Result.new(deleted: deleted, waiting: waiting, failed: failed)
    end
  end
end
