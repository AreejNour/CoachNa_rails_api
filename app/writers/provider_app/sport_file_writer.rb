# Locks: none, chosen by the project owner 2026-12-20. A file changes only if it is still the one that was read. Accepted: when two
# admins approve a coach's last two files in the same few milliseconds, "can now take clients" may not be sent.
module ProviderApp
  # Saves one change of a coach's sport files in one transaction. Stored files go after the commit.
  class SportFileWriter
    # A file was replaced or decided on since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    class << self
      # `rows`: from SportFileMapper.
      def save!(rows)
        ActiveRecord::Base.transaction do
          make_room(rows.gone)
          SportDocumentFile.insert_all!([ rows.added ]) if rows.added
          decide(rows.decided, rows.now) if rows.decided
          GymUser.where(id: rows.coach_id).update_all(approval_waiting_since: rows.waiting_since, updated_at: rows.now) if rows.waiting_since
          tell(rows)
        end
        rows.gone_keys.each { Admin::BannerImage.delete(_1) }
      rescue ActiveRecord::RecordNotUnique
        raise Changed # another file for the same document came first
      end

      # A rejected coach goes back to CoachNa. False when that is no longer so.
      def send_again!(coach_id, now:)
        GymUser.where(id: coach_id, approval_status: "rejected")
               .update_all(approval_status: "waiting", approval_reason: nil, approval_waiting_since: now, updated_at: now) == 1
      end

      private

      def make_room(gone)
        return if gone.empty?

        expect(gone.size, run(<<~SQL, rows: gone.to_json, ids: "{#{gone.pluck(:id).join(",")}}"))
          DELETE FROM sport_document_files t USING jsonb_to_recordset(:rows) w(id uuid, version text)
          WHERE t.id = ANY (CAST(:ids AS uuid[])) AND t.id = w.id AND t.xmin::text = w.version
        SQL
      end

      def decide(file, now)
        expect(1, run(<<~SQL, **file, now: now))
          UPDATE sport_document_files SET status = :status, rejection_reason = :reason, decided_at = :decided_at, decided_by = :decided_by, updated_at = :now
          WHERE id = :id AND xmin::text = :version
        SQL
      end

      # Asked once everything is saved, so the owner never hears "can now take clients" when they can't.
      def tell(rows)
        return if rows.opened && !CoachDocumentsContext.takes_clients?(provider_id: rows.provider_id, coach_id: rows.coach_id, sport: rows.opened)

        CoachApp::Outbox.save_all!(notifications: rows.notices.notifications, messages: rows.notices.messages)
      end

      def expect(count, changed) = (raise Changed if changed != count)
      def run(statement, **binds) = ActiveRecord::Base.lease_connection.update(ActiveRecord::Base.sanitize_sql_array([ statement, binds ]), "Sport file")
    end
  end
end
