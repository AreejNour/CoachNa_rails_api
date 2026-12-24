module Admin
  # The team's decision on an academy's coach. Their files are decided one by one (DecideSportFileOrchestrator). A3: approval no
  # longer waits for documents (the academy holds one set per sport); only a rejection stops a coach.
  module CoachApprovalDecision
    class Error < StandardError; end

    class << self
      def approve!(coach:, admin:)
        decide!(coach) do
          raise Error, "This coach is already approved." if coach.approval_status == "approved"

          was_rejected = coach.approval_status == "rejected"
          coach.update!(approval_status: "approved", approval_reason: nil, approval_decided_at: Time.current, approval_decided_by: admin.id)
          tell!(coach) { _1.approved(standing(coach)) }
          # A3: a coach who was rejected may hold a set again (path 13). Locks: also the academy's provider_sports rows, approved 2026-12-23.
          ProviderApp::DocumentsMark.refresh!(provider_id: coach.provider_id) if was_rejected
        end
      end

      # Also takes back an approval: clients can't book them any more. A4: their booked sessions ahead lose the coach (nobody else
      # is put there) and show in the owner's "Needs a coach"; the owner is told which, to give them to someone else.
      def reject!(coach:, admin:, reason:)
        text = reason!(reason)
        decide!(coach) do
          raise Error, "This coach is already rejected." if coach.approval_status == "rejected"

          coach.update!(approval_status: "rejected", approval_reason: text, approval_decided_at: Time.current, approval_decided_by: admin.id)
          sessions = booked_ahead(coach)
          tell!(coach) { _1.rejected_with_sessions(text, sessions) }
          unassign!(coach, sessions, admin)
          # A3: a rejected coach holds no set any more. Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23.
          ProviderApp::DocumentsMark.refresh!(provider_id: coach.provider_id)
        end
      end

      # What to write to the owner when files were rejected: their reasons, each with its document.
      def suggested_reason(documents)
        documents.entries.select { _1.open&.status == "rejected" }.map { "#{_1.document.name_en}: #{_1.open.rejection_reason}" }.join("\n")
      end

      def reason!(value)
        text = Admin::ReasonText.clean(value)
        raise Error, "Write a reason, so the owner knows what to fix." if text.empty?
        raise Error, "The reason must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(text)

        text
      end

      private

      def decide!(coach)
        coach.with_lock do
          raise Error, "This coach was removed." if coach.status == "removed"

          yield
        end
        coach
      end

      def tell!(coach)
        notice = yield ProviderApp::CoachNoticeService.new(coach, owner: ProviderApp::CoachDocumentsContext.owner(coach.provider_id))
        rows = ProviderApp::OwnerNoticeMapper.call([ notice ], now: Time.current)
        CoachApp::Outbox.save_all!(notifications: rows.notifications, messages: rows.messages)
      end

      # The coach's sessions ahead that clients have booked: one query (session_slots by coach_id, session_slots_coach_idx), with
      # each row's version.
      def booked_ahead(coach)
        SessionSlot.select("session_slots.*, session_slots.xmin::text AS row_version").where(coach_id: coach.id, status: "open")
                   .where("starts_at > ? AND booked_count > 0", Time.current).order(:starts_at).includes(:branch).to_a
      end

      # A4: one versioned update for all of them; a session changed since it was read (a booking, a move) undoes the decision.
      # No calendar lock: a session with no coach takes nobody's hour.
      UNASSIGN_SQL = <<~SQL.freeze
        UPDATE session_slots t
        SET coach_id = NULL, coach_changed_at = :now, coach_changed_from_name = :name, coach_change_note = NULL, coach_changed_by = :admin_id,
            coach_changed_by_admin = true, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text)
        WHERE t.id = ANY (CAST(:ids AS uuid[])) AND t.id = w.id AND t.xmin::text = w.version AND t.coach_id = :coach_id
      SQL

      def unassign!(coach, sessions, admin)
        return if sessions.empty?

        rows = sessions.map { { id: _1.id, version: _1.row_version } }
        statement = ActiveRecord::Base.sanitize_sql_array([ UNASSIGN_SQL, { now: Time.current, name: coach.name, admin_id: admin.id, coach_id: coach.id,
                                                                            rows: rows.to_json, ids: "{#{rows.pluck(:id).join(",")}}" } ])
        changed = ActiveRecord::Base.lease_connection.exec_update(statement, "Coach rejected")
        raise Error, "The coach's sessions changed meanwhile. Try again." if changed != rows.size
      end

      # What is left before clients can book an approved coach (CoachNoticeService::APPROVED). A3: approval doesn't open bookings
      # any more (a coach who isn't rejected takes clients once the academy's set is approved); the words of each standing are
      # Node's (src/notify/catalog/places.ts), reworded at integration.
      def standing(coach)
        provider = coach.provider
        return :academy_waits if provider.status != "approved"
        # A4 review: at an academy a time with no coach is nobody's yet, not the owner's.
        mine = coach.is_owner && provider.kind != "academy" ? [ nil, coach.id ] : coach.id
        return :no_times if provider.availability_rules.where(published: true, coach_id: mine).none?

        Admin::ProviderGoLive.missing(provider).empty? ? :open : :gaps
      end
    end
  end
end
