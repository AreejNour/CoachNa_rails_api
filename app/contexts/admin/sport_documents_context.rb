# Query shape: plain queries, one for each list. Approved by the project owner 2026-12-20
# (docs/superpowers/plans/2026-12-20-sport-documents-step-1.md). The list of documents is tiny and read whole; who to tell asks for about
# half of all academies, so Postgres reads those tables whole too. It runs only when admin adds a document.
# Sports table (Node 0116): who to tell reads provider_sports by sport id (sports table design, rule 1), and the sports are one
# more tiny query, read whole (D3/D4, approved 2026-12-21).
# Who to tell, from the sport's places and each place and owner by id, so coaches and places are never read whole: 4.9 → 10.3 ms
# on 2,000 places (a quarter teach swimming), accepted for no whole-table read. Approved 2026-12-22
# (docs/superpowers/plans/2026-12-22-step-14-part-2.md, D2).
module Admin
  # The sports, their documents, and who hears of a new one.
  class SportDocumentsContext < ApplicationContext
    # The owner of each academy that isn't closed and has this sport in its own list (provider_sports): from that sport's
    # places, each place and then its owners by id, so no table is read whole.
    OWNERS_SQL = <<~SQL.freeze
      SELECT o.* FROM provider_sports ps
      CROSS JOIN LATERAL (
        SELECT p.id FROM providers p WHERE p.id = ps.provider_id AND p.kind = 'academy' AND p.status IN (:open) OFFSET 0
      ) p
      CROSS JOIN LATERAL (
        SELECT o.* FROM gym_users o WHERE o.provider_id = p.id AND o.is_owner AND o.status <> 'removed' OFFSET 0
      ) o
      WHERE ps.sport_id = CAST(:sport AS uuid)
    SQL

    class << self
      # Every sport, in position order.
      def sports = Sport.ordered.to_a

      # The sport with this key from a form or a link, or nil.
      def sport(key) = (Sport.find_by(key: key) if key.is_a?(String))

      # The same, with `row_version` (its xmin as text), which the edit form sends back so the save can see whether it changed.
      def sport_to_edit(key) = (Sport.select("sports.*, sports.xmin::text AS row_version").find_by(key: key) if key.is_a?(String))

      # What is asked for now, in the order it was added.
      def documents = rows("SELECT * FROM sport_documents WHERE archived_at IS NULL ORDER BY created_at, id").map { SportDocument.instantiate(_1) }

      # `sport_id`: the new document's sport.
      def owners_to_tell(sport_id)
        rows(OWNERS_SQL, sport: sport_id, open: ProviderApp::SportDocumentService::OPEN_STATUSES).map { GymUser.instantiate(_1) }
      end
    end
  end
end
