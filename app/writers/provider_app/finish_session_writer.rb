# Lock: none. The finish is one UPDATE guarded on the row's version and on `finished_at IS NULL`; when it matches nothing the
# orchestrator reads again, at most 3 times. Approved by the project owner 2026-12-22
# (docs/superpowers/plans/2026-12-22-finished-sessions-and-calendar-db-plan.md, D2 option L1).
module ProviderApp
  # Saves a finished session, the stamp on its bookings and the questions to its clients, in one transaction of four statements
  # whatever the number of clients.
  class FinishSessionWriter
    # The session changed since it was read (finished by someone else, a booking, a move). Nothing is saved; read again.
    Changed = Class.new(StandardError)

    def self.save!(rows) = new(rows).save!

    def initialize(rows) = @rows = rows

    def save!
      ActiveRecord::Base.transaction do
        finish
        # Who was asked, as the old "How was it?" sweep stamped it.
        run(<<~SQL, id: @rows.session[:id])
          UPDATE bookings SET rate_asked_at = :now
          WHERE slot_id = :id AND status = 'booked' AND rate_asked_at IS NULL
        SQL
        CoachApp::Outbox.save_all!(notifications: @rows.notifications, messages: @rows.messages)
      end
    end

    private

    # Only the session as it was read, and only once: the transaction that finishes it is the one that asks its clients.
    def finish
      changed = run(<<~SQL, **@rows.session)
        UPDATE session_slots SET finished_at = :finished_at, finished_by = :finished_by, updated_at = :now
        WHERE id = :id AND xmin::text = :version AND finished_at IS NULL AND status = 'open'
      SQL
      raise Changed unless changed == 1
    end

    def run(statement, **binds) = connection.exec_update(ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ]), "Session finish")
    def connection = ActiveRecord::Base.lease_connection
  end
end
