# Query shape: one query, the page as a CTE and every name looked up by id, so no table is read in full. Approved by the project
# owner 2026-12-20 (docs/superpowers/specs/2026-12-20-report-and-block-design.md).
module Admin
  # A page of the reports, and one report. New ones oldest first, decided ones newest first.
  class ReportsContext < ApplicationContext
    PER_PAGE = 50
    # `total`: of the whole list.
    Page = Data.define(:rows, :total)

    SHOWN_SQL = <<~SQL.freeze
      SELECT r.*,
             (SELECT full_name FROM clients WHERE id = r.client_id) AS client_name,
             (SELECT name FROM providers WHERE id = r.provider_id) AS provider_name,
             CASE WHEN r.reporter_type = 'staff' THEN (SELECT name FROM gym_users WHERE id = r.reporter_id)
                  ELSE (SELECT full_name FROM clients WHERE id = r.reporter_id) END AS reporter_name,
             (SELECT name FROM admins WHERE id = r.decided_by) AS admin_name,
             m.sender_type, m.sender_id, (SELECT name FROM gym_users WHERE id = m.sender_id) AS staff_name,
             COALESCE(m.body, v.body) AS body, m.attachment_key IS NOT NULL AS photo, v.rating,
             COALESCE(m.hidden_at IS NOT NULL, v.status = 'hidden', false) AS hidden
      FROM page r
      LEFT JOIN LATERAL (SELECT * FROM messages WHERE id = r.target_id AND r.target_type = 'message' OFFSET 0) m ON true
      LEFT JOIN LATERAL (SELECT * FROM training_reviews WHERE id = r.target_id AND r.target_type = 'review' OFFSET 0) v ON true
    SQL

    class << self
      def page(status:, number:)
        order = status == "open" ? "ASC" : "DESC"
        found = rows(<<~SQL, status: status, limit: PER_PAGE, offset: (number - 1) * PER_PAGE)
          WITH page AS MATERIALIZED (
            SELECT *, count(*) OVER () AS total FROM content_reports WHERE status = :status ORDER BY created_at #{order}, id LIMIT :limit OFFSET :offset
          )
          #{SHOWN_SQL} ORDER BY r.created_at #{order}, r.id
        SQL
        Page.new(rows: found, total: found.first&.fetch("total") || 0)
      end

      def one(id) = rows("WITH page AS MATERIALIZED (SELECT * FROM content_reports WHERE id = CAST(:id AS uuid)) #{SHOWN_SQL}", id: uuid(id)).first
    end
  end
end
