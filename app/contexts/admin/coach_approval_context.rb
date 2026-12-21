# Query shape: one query that starts from the coaches and files waiting for review (gym_users_waiting_idx and
# sport_document_files_waiting_idx, Node migration 0118) and looks up each coach, their place and their sports by id
# (LATERAL ... OFFSET 0), so no table is read whole. Measured on 5,864 coaches with 40 waiting: 10 ms reading every coach
# and place before, 5.6 ms now, still 4 queries for the count. Approved by the project owner 2026-12-22
# (docs/superpowers/plans/2026-12-22-step-14-part-2.md, D1 option B1). A read: no lock.
module Admin
  # The academy coaches waiting for the team (CoachApprovalQueue decides which of them are ready).
  class CoachApprovalContext < ApplicationContext
    # Not decided yet, or approved with a new file to check; of an academy that was sent in or approved; oldest first. The
    # filters are those of the scope this replaces, word for word.
    WAITING_SQL = <<~SQL.freeze
      WITH ids AS (
        SELECT id FROM gym_users WHERE approval_status = 'waiting'
        UNION
        SELECT gym_user_id FROM sport_document_files WHERE status = 'waiting' AND gym_user_id IS NOT NULL
      )
      SELECT u.*, to_jsonb(p) AS provider_row, sp.sports AS sport_rows
      FROM ids
      CROSS JOIN LATERAL (SELECT * FROM gym_users u WHERE u.id = ids.id OFFSET 0) u
      CROSS JOIN LATERAL (
        SELECT * FROM providers p WHERE p.id = u.provider_id AND p.kind = 'academy' AND p.status IN ('pending_review', 'approved') OFFSET 0
      ) p
      CROSS JOIN LATERAL (
        SELECT coalesce(jsonb_agg(to_jsonb(s) ORDER BY s.position, s.id), '[]'::jsonb) AS sports
        FROM coach_sports cs JOIN sports s ON s.id = cs.sport_id WHERE cs.gym_user_id = u.id
      ) sp
      WHERE u.status <> 'removed' AND u.coaches
        AND (u.approval_status = 'waiting' OR (u.approval_status = 'approved' AND u.id IN (
          SELECT gym_user_id FROM sport_document_files WHERE status = 'waiting' AND gym_user_id IS NOT NULL)))
      ORDER BY u.approval_waiting_since, u.id
    SQL

    class << self
      # The waiting coaches, each with its place and its sports (coach_sports with their sport) already loaded.
      def waiting
        rows(WAITING_SQL).map do |row|
          provider = models(Provider, [ JSON.parse(row.delete("provider_row")) ]).first
          sports = models(Sport, JSON.parse(row.delete("sport_rows")))
          GymUser.instantiate(row).tap do |coach|
            coach.association(:provider).target = provider
            links = sports.map do |sport|
              CoachSport.instantiate("gym_user_id" => coach.id, "sport_id" => sport.id).tap { _1.association(:sport).target = sport }
            end
            coach.association(:coach_sports).target = links
            coach.association(:coach_sports).loaded!
          end
        end
      end
    end
  end
end
