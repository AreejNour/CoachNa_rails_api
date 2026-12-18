# Locks: none, chosen by the project owner 2026-12-18. The coming sessions are cancelled or deleted only while still open
# with no seat taken, in the same statement; a client's booking holds its session and takes a seat, so either it came
# first (fewer rows match: Changed, read again, and the deletion is refused) or it waits and then finds the session gone.
# Every other row changes only if its version (xmin) is the one read.
module ProviderApp
  # Saves a deleted account in one transaction, one statement for each kind of change. Files go after the commit.
  class DeleteAccountWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    def self.save!(rows) = new(rows).save!

    def initialize(rows) = @rows = rows

    def save!
      ActiveRecord::Base.transaction do
        sessions
        expect(@rows.stop_times, run(<<~SQL, rows: json(@rows.stop_times)))
          UPDATE availability_rules t SET published = false, updated_at = :now
          FROM jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version
        SQL
        packages
        people
        place
        forget
        messages
      end
      delete_files
    end

    private

    def sessions
      expect(@rows.cancel_sessions, run(<<~SQL, ids: list(@rows.cancel_sessions)))
        UPDATE session_slots SET status = 'cancelled', cancelled_at = :now, updated_at = :now
        WHERE id = ANY (CAST(:ids AS uuid[])) AND status = 'open' AND booked_count = 0
      SQL
      expect(@rows.delete_sessions, run(<<~SQL, ids: list(@rows.delete_sessions)))
        DELETE FROM session_slots s WHERE s.id = ANY (CAST(:ids AS uuid[])) AND s.status = 'open' AND s.booked_count = 0
          AND NOT EXISTS (SELECT 1 FROM bookings b WHERE b.slot_id = s.id)
      SQL
    end

    def packages
      expect(@rows.end_packages, run(<<~SQL, rows: json(@rows.end_packages)))
        UPDATE subscriptions t SET status = 'cancelled' FROM jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
      expect(@rows.flag_payments, run(<<~SQL, rows: json(@rows.flag_payments)))
        UPDATE payments t SET refund_needed_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text)
        WHERE t.id = w.id AND t.xmin::text = w.version AND t.refund_needed_at IS NULL
      SQL
      expect(@rows.retag_catalog, run(<<~SQL, rows: json(@rows.retag_catalog)))
        UPDATE provider_packages t SET sport = w.sport, updated_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text, sport text)
        WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
    end

    # Marked deleted; the name stays, what reaches them goes.
    def people
      expect(@rows.people, run(<<~SQL, rows: json(@rows.people)))
        UPDATE gym_users t SET status = 'removed', deleted_at = :now, password_hash = NULL, email = NULL, phone = w.phone, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, phone text) WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
    end

    def place
      return unless @rows.place

      expect([ @rows.place ], run("UPDATE providers SET status = 'deleted', updated_at = :now WHERE id = :id AND xmin::text = :version", **@rows.place))
      ProviderStatusChange.insert_all!([ @rows.place_change ])
      # Clients' waiting requests for a new time: nobody is left to answer them.
      run("UPDATE session_replacement_requests SET status = 'withdrawn', decided_at = :now WHERE provider_id = :id AND status = 'pending'", id: @rows.place[:id])
    end

    # Sign-ins on every phone, push tokens, waiting codes, cards and documents.
    def forget
      people = list(@rows.forget_people)
      run("DELETE FROM provider_refresh_tokens WHERE gym_user_id = ANY (CAST(:ids AS uuid[]))", ids: people)
      run("DELETE FROM device_tokens WHERE owner_type = 'provider' AND owner_id = ANY (CAST(:ids AS uuid[]))", ids: people)
      run("DELETE FROM phone_verifications WHERE phone = ANY (CAST(:phones AS text[]))", phones: text_list(@rows.forget_phones)) if @rows.forget_phones.any?
      run("DELETE FROM coach_cards WHERE id = ANY (CAST(:ids AS uuid[]))", ids: list(@rows.forget_cards)) if @rows.forget_cards.any?
      run("DELETE FROM documents WHERE id = ANY (CAST(:ids AS uuid[]))", ids: list(@rows.forget_documents)) if @rows.forget_documents.any?
    end

    # The bell rows and their pushes together, published once the save is committed (CoachApp::Outbox).
    def messages
      return if @rows.pushes.empty?

      Notification.insert_all!(@rows.notifications)
      OutboxMessage.insert_all!(@rows.pushes)
      ids = @rows.pushes.pluck(:id)
      ActiveRecord.after_all_transactions_commit { CoachApp::Outbox.publish_after_commit(ids) }
    end

    # A file that fails to go is logged: the account is deleted all the same.
    def delete_files
      @rows.card_keys.each { |key| forget_file("card") { Storage.current.delete(key) } }
      @rows.document_paths.each { |path| forget_file("document") { DocumentStorage.delete(path) } }
    end

    def forget_file(what)
      yield
    rescue StandardError => error
      Rails.logger.warn("[delete_account] #{what} file not deleted: #{error.class}")
    end

    def expect(rows, touched) = (raise Changed if touched != rows.size)
    def run(statement, **binds) = rows_touched(ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ]))
    def rows_touched(statement) = ActiveRecord::Base.lease_connection.exec_update(statement, "Delete account")
    def json(rows) = rows.to_json
    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def text_list(values) = "{#{values.map { "\"#{_1.to_s.gsub(/["\\]/) { |c| "\\#{c}" }}\"" }.join(",")}}"
  end
end
