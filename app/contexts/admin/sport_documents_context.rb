# Query shape: plain queries, one for each list. Approved by the project owner 2026-12-20
# (docs/superpowers/plans/2026-12-20-sport-documents-step-1.md). The list of documents is tiny and read whole; who to tell asks for about
# half of all academies, so Postgres reads those tables whole too. It runs only when admin adds a document.
module Admin
  # The list of sport documents, and who hears of a new one.
  class SportDocumentsContext < ApplicationContext
    # The owner of each academy that isn't closed and has a coach of this sport; once, however many coaches.
    OWNERS_SQL = <<~SQL.freeze
      SELECT o.* FROM gym_users o JOIN providers p ON p.id = o.provider_id
      WHERE o.is_owner AND o.status <> 'removed' AND p.kind = 'academy' AND p.status IN (:open) AND EXISTS (
        SELECT 1 FROM gym_users c
        WHERE c.provider_id = p.id AND c.coaches AND c.status <> 'removed'
          AND (CASE WHEN jsonb_array_length(p.sports) > 0 THEN p.sports ELSE c.sports END) @> jsonb_build_array(CAST(:sport AS text))
      )
    SQL

    class << self
      # What is asked for now, in the order it was added.
      def documents = rows("SELECT * FROM sport_documents WHERE archived_at IS NULL ORDER BY created_at, id").map { SportDocument.instantiate(_1) }

      def owners_to_tell(sport)
        rows(OWNERS_SQL, sport: sport, open: ProviderApp::SportDocumentService::OPEN_STATUSES).map { GymUser.instantiate(_1) }
      end
    end
  end
end
