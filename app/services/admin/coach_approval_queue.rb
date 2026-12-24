# Query shape: W2, one count query. Approved 2026-12-23. (The list page keeps CoachApprovalContext::WAITING_SQL.)
module Admin
  # The academy coaches waiting for the team, oldest first: those not decided yet (documents or not: A3, the team reviews each
  # new coach without waiting for them), and approved ones with a new file of a sport they teach (a sport added later, a new
  # document, or a renewal). Only academies that were sent in or approved: while one is still being set up there is nothing to check.
  module CoachApprovalQueue
    # W2: the filters of CoachApprovalContext::WAITING_SQL, counted in one query, from the rows waiting for review only
    # (gym_users_waiting_idx, sport_document_files_waiting_idx); each coach and place by id. This runs on every admin page,
    # for the sidebar badge.
    COUNT_SQL = <<~SQL.freeze
      WITH ids AS (SELECT id FROM gym_users WHERE approval_status = 'waiting'
                   UNION SELECT gym_user_id FROM sport_document_files WHERE status = 'waiting' AND gym_user_id IS NOT NULL)
      SELECT count(*) FROM ids CROSS JOIN LATERAL (SELECT * FROM gym_users u WHERE u.id = ids.id OFFSET 0) u
      WHERE u.status <> 'removed' AND u.coaches
        AND EXISTS (SELECT 1 FROM providers p WHERE p.id = u.provider_id AND p.kind = 'academy' AND p.status IN ('pending_review', 'approved'))
        AND (u.approval_status = 'waiting' OR (u.approval_status = 'approved' AND EXISTS (
          SELECT 1 FROM sport_document_files f
          JOIN sport_documents d ON d.id = f.sport_document_id AND d.archived_at IS NULL AND d.from_academy_coach
          WHERE f.gym_user_id = u.id AND f.status = 'waiting'
            -- a sport they teach; an owner also any sport the academy offers (A3)
            AND (EXISTS (SELECT 1 FROM coach_sports cs WHERE cs.gym_user_id = u.id AND cs.sport_id = d.sport_id)
                 OR (u.is_owner AND EXISTS (SELECT 1 FROM provider_sports ps WHERE ps.provider_id = u.provider_id AND ps.sport_id = d.sport_id))))))
    SQL

    # `to_check`: the coaches the badge counts, oldest first. `all`: every coach waiting for review (the list's All tab), also
    # approved ones whose new file is of a document no longer asked for. `documents`: of them all (CoachDocumentsDto).
    Queue = Data.define(:to_check, :all, :documents)

    # Each with its place and sports loaded (CoachApprovalContext).
    def self.waiting = CoachApprovalContext.waiting

    def self.queue
      coaches = waiting.to_a
      documents = ProviderApp::CoachDocumentsDto.load(coaches)
      to_check = coaches.select { _1.approval_status == "waiting" || documents.for(_1).to_check? }
      Queue.new(to_check: to_check, all: coaches, documents: documents)
    end

    def self.count = ActiveRecord::Base.lease_connection.select_value(COUNT_SQL, "Coach approval count").to_i
  end
end
