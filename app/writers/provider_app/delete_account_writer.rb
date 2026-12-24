# Locks: none, chosen by the project owner 2026-12-18. Every row changes only if its version (xmin) is the one read. A
# client's booking holds its session and takes a seat, so either it came first (fewer rows match: Changed, read again and
# decide again) or it waits and then finds the session gone. What can arrive without touching a row we read (a payment that
# lands, sessions the hourly job adds) is looked for at the end.
# People and packages are found by id (LATERAL, then the row itself): joined to the list, Postgres read every coach (2.8 ms)
# and every package (4.1 → 0.4 ms). Approved 2026-12-22 (docs/superpowers/plans/2026-12-22-step-14-part-2.md, D3).
# Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23.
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
        nothing_left!
        # A3: a coach who leaves holds no set any more. A deleted place needs no mark.
        DocumentsMark.refresh!(provider_id: @rows.leaving[:provider_id]) unless @rows.place
      end
      delete_files
    end

    private

    def sessions
      expect(@rows.cancel_sessions, run(<<~SQL, rows: json(@rows.cancel_sessions), by: @rows.by))
        UPDATE session_slots t SET status = 'cancelled', cancelled_at = :now, cancelled_by = :by, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
      expect(@rows.delete_sessions, run(<<~SQL, rows: json(@rows.delete_sessions)))
        DELETE FROM session_slots s USING jsonb_to_recordset(:rows) w(id uuid, version text) WHERE s.id = w.id AND s.xmin::text = w.version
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
      expect(@rows.flag_shares, run(<<~SQL, rows: json(@rows.flag_shares)))
        UPDATE group_purchase_people t SET refund_needed_at = :now, updated_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text)
        WHERE t.id = w.id AND t.xmin::text = w.version AND t.refund_needed_at IS NULL
      SQL
      expect(@rows.retag_catalog, run(<<~SQL, rows: json(@rows.retag_catalog)))
        UPDATE provider_packages t SET archived_at = :now, updated_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text, sport_id uuid)
        CROSS JOIN LATERAL (SELECT x.ctid AS row FROM provider_packages x WHERE x.id = w.id OFFSET 0) l
        WHERE t.ctid = l.row AND t.xmin::text = w.version
      SQL
    end

    # Marked deleted; the name stays, what reaches them goes.
    def people
      expect(@rows.people, run(<<~SQL, rows: json(@rows.people)))
        UPDATE gym_users t SET status = 'removed', deleted_at = :now, password_hash = NULL, email = NULL, phone = w.phone, blocked_phone_mark = w.mark, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, phone text, mark text)
        CROSS JOIN LATERAL (SELECT x.ctid AS row FROM gym_users x WHERE x.id = w.id OFFSET 0) l
        WHERE t.ctid = l.row AND t.xmin::text = w.version
      SQL
    end

    def place
      return unless @rows.place

      expect([ @rows.place ], run("UPDATE providers SET status = 'deleted', updated_at = :now WHERE id = :id AND xmin::text = :version", **@rows.place))
      ProviderStatusChange.insert_all!([ @rows.place_change ])
      # Clients' waiting requests for a new time: nobody is left to answer them.
      run("UPDATE session_replacement_requests SET status = 'withdrawn', decided_at = :now WHERE provider_id = :id AND status = 'pending'", id: @rows.place[:id])
    end

    # Sign-ins on every phone, push tokens, waiting codes, sport documents and documents.
    def forget
      people = list(@rows.forget_people)
      run("DELETE FROM provider_refresh_tokens WHERE gym_user_id = ANY (CAST(:ids AS uuid[]))", ids: people)
      run("DELETE FROM device_tokens WHERE owner_type = 'provider' AND owner_id = ANY (CAST(:ids AS uuid[]))", ids: people)
      run("DELETE FROM phone_verifications WHERE phone = ANY (CAST(:phones AS text[]))", phones: text_list(@rows.forget_phones)) if @rows.forget_phones.any?
      run("DELETE FROM sport_document_files WHERE id = ANY (CAST(:ids AS uuid[]))", ids: list(@rows.forget_sport_files)) if @rows.forget_sport_files.any?
      run("DELETE FROM documents WHERE id = ANY (CAST(:ids AS uuid[]))", ids: list(@rows.forget_documents)) if @rows.forget_documents.any?
    end

    # Added since we read: a session by the hourly job (it holds the weekly time while it adds, so stopping that time above
    # waited for it), or a payment that landed and started a package or confirmed a seat.
    def nothing_left!
      left = ActiveRecord::Base.lease_connection.select_value(sql(<<~SQL, **@rows.leaving, cancelled: list(@rows.cancel_sessions.pluck(:id))))
        SELECT (SELECT count(*) FROM session_slots WHERE provider_id = :provider_id AND status = 'open' AND starts_at > :now
                  AND (CAST(:coach_id AS uuid) IS NULL OR coach_id = CAST(:coach_id AS uuid)))
             + (SELECT count(*) FROM bookings b JOIN subscriptions s ON s.id = b.subscription_id AND s.status = 'active'
                 WHERE b.slot_id = ANY (CAST(:cancelled AS uuid[])) AND b.status = 'booked' AND CAST(:coach_id AS uuid) IS NULL)
             + (SELECT count(*) FROM subscriptions WHERE provider_id = :provider_id AND CAST(:coach_id AS uuid) IS NULL AND partner_type = 'training'
                  AND status = 'active' AND provider_package_id IS NOT NULL AND ends_at > :now AND sessions_used < sessions_total)
      SQL
      raise Changed if left.positive?
    end

    # The bell rows and their pushes, emails and WhatsApp messages. Left for the worker's sweeper to send (every 30 seconds):
    # publishing them here would be a query for each, and a large academy has hundreds.
    def messages
      return if @rows.outbox.empty?

      Notification.insert_all!(@rows.notifications) if @rows.notifications.any?
      OutboxMessage.insert_all!(@rows.outbox)
    end

    # A file that fails to go is logged: the account is deleted all the same.
    def delete_files
      @rows.sport_file_keys.each { |key| forget_file("sport document") { Storage.current.delete(key) } }
      @rows.document_paths.each { |path| forget_file("document") { DocumentStorage.delete(path) } }
    end

    def forget_file(what)
      yield
    rescue StandardError => error
      Rails.logger.warn("[delete_account] #{what} file not deleted: #{error.class}")
    end

    def expect(rows, touched) = (raise Changed if touched != rows.size)
    def run(statement, **binds) = rows_touched(sql(statement, **binds))
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ])
    def rows_touched(statement) = ActiveRecord::Base.lease_connection.exec_update(statement, "Delete account")
    def json(rows) = rows.to_json
    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def text_list(values) = "{#{values.map { "\"#{_1.to_s.gsub(/["\\]/) { |c| "\\#{c}" }}\"" }.join(",")}}"
  end
end
