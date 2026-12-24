# Locks: none, chosen by the project owner 2026-12-20. A file changes only if it is still the one that was read.
# Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23. "Sport opened" is sent by the save whose
# refresh turned the mark true, so two approvals at once send it once.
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
          # A3: the academy's saved mark, after every change to the files (the outbox rows below don't touch it).
          opened = DocumentsMark.refresh!(provider_id: rows.provider_id, sport_ids: [ rows.sport_id ])
          tell(rows, opened)
        end
        rows.gone_keys.each { Admin::BannerImage.delete(_1) }
      rescue ActiveRecord::RecordNotUnique
        raise Changed # another file for the same document came first
      end

      # A rejected coach goes back to CoachNa. False when that is no longer so. Not rejected any more, they may hold a set again (A3).
      def send_again!(coach_id, provider_id:, now:)
        ActiveRecord::Base.transaction do
          sent = GymUser.where(id: coach_id, approval_status: "rejected")
                        .update_all(approval_status: "waiting", approval_reason: nil, approval_waiting_since: now, updated_at: now) == 1
          DocumentsMark.refresh!(provider_id: provider_id) if sent
          sent
        end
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

      # Once everything is saved: "sport opened" only when this save's refresh turned the academy's mark of that sport true (`opened`).
      def tell(rows, opened)
        return if rows.opened && opened.exclude?(rows.opened)

        CoachApp::Outbox.save_all!(notifications: rows.notices.notifications, messages: rows.notices.messages)
      end

      def expect(count, changed) = (raise Changed if changed != count)
      def run(statement, **binds) = ActiveRecord::Base.lease_connection.update(ActiveRecord::Base.sanitize_sql_array([ statement, binds ]), "Sport file")
    end
  end
end
