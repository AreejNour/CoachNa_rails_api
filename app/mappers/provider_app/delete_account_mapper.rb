module ProviderApp
  # What the services decided about a deleted account, as rows with the tables' own columns, and the messages that go out.
  class DeleteAccountMapper
    # Rows that change carry `version` (see DeleteAccountContext). `forget_*`: rows deleted whatever they hold now.
    # `sport_file_keys`, `document_paths`: files deleted after the save. `notifications`: none (the writer still takes them). `outbox`:
    # `notify` rows (Notify.row): the owner told a coach left, each client told the place closed, and an email for each booked
    # session that is cancelled (no WhatsApp: owner decision 2026-12-23).
    Rows = Data.define(:now, :by, :people, :place, :leaving, :place_change, :stop_times, :cancel_sessions, :delete_sessions, :end_packages, :flag_payments, :flag_shares,
                       :retag_catalog, :forget_people, :forget_phones, :forget_sport_files, :forget_documents, :sport_file_keys, :document_paths,
                       :notifications, :outbox)

    def self.call(...) = new(...).call

    def initialize(account, erase:, stopped:, clear:, packages:)
      @account, @erase, @stopped, @clear, @packages = account, erase, stopped, clear, packages
      @now = account.now
    end

    def call
      messages = [ owner_message, *client_messages ].compact.each_with_index.map { |request, i| Notify.row(**request, at: @now + (i / 1_000_000r)) }
      Rows.new(
        now: @now, by: @account.user.id,
        people: @erase.people.map { { id: _1.id, version: _1.version, phone: AccountService.placeholder_phone(_1.id), mark: _1.mark } },
        place: @erase.place && { id: @erase.place.id, version: @erase.place.version },
        leaving: { provider_id: @account.provider.id, coach_id: (@account.user.id unless @account.owner?) },
        place_change: @erase.place && { provider_id: @erase.place.id, from_status: @account.provider.status, to_status: "deleted",
                                         reason: "Deleted by its owner from the coach app", created_at: @now },
        stop_times: @stopped.map { read(_1) },
        cancel_sessions: @clear.cancel.map { read(_1) }, delete_sessions: @clear.delete.map { read(_1) },
        end_packages: @packages.packages.map { read(_1) },
        flag_payments: @packages.payments.map { { id: _1.payment_id, version: _1.payment_version } },
        flag_shares: @packages.shares.map { { id: _1.share_id, version: _1.share_version } },
        retag_catalog: @packages.catalog.map { { id: _1.id, version: _1.version, sport_id: _1.sport_id } },
        forget_people: @erase.people.map(&:id), forget_phones: @erase.people.map(&:phone).compact.uniq,
        forget_sport_files: @erase.sport_file_keys.keys, forget_documents: @erase.document_paths.keys,
        sport_file_keys: @erase.sport_file_keys.values.compact, document_paths: @erase.document_paths.values.compact,
        notifications: [], outbox: messages + cancelled_session_messages
      )
    end

    private

    def read(row) = { id: row.id, version: row.version }

    # An academy coach left: the owner hears it (Node's academy_coach.left). Their name is a fact: the account is erased by then.
    def owner_message
      return unless @erase.tell_owner

      { type: "academy_coach.left", channels: %w[in_app push], to: { type: "provider", id: @erase.tell_owner }, refs: { coachId: @account.user.id },
        facts: { name: @erase.leaving_name.to_s } }
    end

    # The place closed: each client with a package they still use or a session ahead hears it once (Node's place.closed). An academy
    # is named; a private coach is a person who deleted their account, so never.
    def client_messages
      named = @account.academy? ? { providerName: @account.provider.name.to_s } : {}
      booked = @account.seats.to_set(&:client_id)
      (@packages.packages.map(&:client_id) | booked.to_a).map do |client_id|
        { type: "place.closed", channels: %w[in_app push], to: { type: "client", id: client_id }, refs: { providerId: @account.provider.id },
          facts: { **named, sessionsCancelled: booked.include?(client_id) } }
      end
    end

    # Nobody should turn up to a cancelled session: an email for each (no WhatsApp: owner decision 2026-12-23), as when the owner cancels one
    # (SessionNoticeService#cancelled), as `notify` rows (Notify.row; Node's session.cancelled.closed). The names go as facts: the
    # account is erased by then. A private coach is never named, nor their branch.
    def cancelled_session_messages
      @account.seats.uniq { [ _1.client_id, _1.session.id ] }.map do |seat|
        session = seat.session
        names = @account.academy? ? { branchName: seat.branch_name, providerName: @account.provider.name } : { unnamed: true }
        Notify.row(type: "session.cancelled.closed", channels: %w[email], to: { type: "client", id: seat.client_id }, refs: { slotId: session.id },
                   facts: { startsAt: session.starts_at.utc.iso8601(3), coachId: session.coach_id, **names }.compact, at: @now)
      end
    end
  end
end
