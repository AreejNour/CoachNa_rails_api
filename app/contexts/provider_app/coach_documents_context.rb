# Query shape: two plain queries, the documents and then the files. Approved by the project owner 2026-12-20
# (docs/superpowers/plans/2026-12-20-sport-documents-step-1.md). `sport_documents` is read whole: it is tiny, and Postgres prefers that
# to its index. Sports table (Node 0116): the documents join `sports` in the outer SELECT. Approved (D1, 2026-12-21).
# The third query, the coaches' own sports: each coach looked up by id (unnest ... LATERAL ... OFFSET 0), so coach_sports is
# never read whole. Approved 2026-12-22 (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 3).
module ProviderApp
  # The documents CoachNa requires of academy coaches, and what these coaches sent.
  class CoachDocumentsContext < ApplicationContext
    # `documents`: each with its sport. `files`: rows of sport_document_files, each with its version (`row_version`, xmin).
    # `taught`: each coach's own sport ids (coach_sports); a coach with none is missing.
    Loaded = Data.define(:documents, :files, :taught)

    DOCUMENTS_SQL = <<~SQL.freeze
      SELECT d.*, to_jsonb(s) AS sport_row FROM sport_documents d JOIN sports s ON s.id = d.sport_id
      WHERE d.archived_at IS NULL AND d.from_academy_coach ORDER BY d.created_at, d.id
    SQL
    FILES_SQL = <<~SQL.freeze
      SELECT *, xmin::text AS row_version FROM sport_document_files WHERE gym_user_id = ANY (CAST(:coaches AS uuid[]))
    SQL
    TAUGHT_SQL = <<~SQL.freeze
      SELECT t.gym_user_id, t.sport_id FROM unnest(CAST(:coaches AS uuid[])) c(id)
      CROSS JOIN LATERAL (SELECT gym_user_id, sport_id FROM coach_sports WHERE gym_user_id = c.id OFFSET 0) t
    SQL

    class << self
      # The documents of every sport, and the files and own sports of these coaches.
      def load(coaches:)
        ids = uuid_list(coaches.map(&:id))
        Loaded.new(documents: documents, files: rows(FILES_SQL, coaches: ids).map { SportDocumentFile.instantiate(_1) },
                   taught: rows(TAUGHT_SQL, coaches: ids).group_by { _1["gym_user_id"] }.transform_values { |list| list.map { _1["sport_id"] } })
      end

      # Each with its sport, read in the same query.
      def documents
        rows(DOCUMENTS_SQL).map do |row|
          sport = models(Sport, [ JSON.parse(row.delete("sport_row")) ]).first
          SportDocument.instantiate(row).tap { _1.association(:sport).target = sport }
        end
      end

      # The academy's owner, or nil.
      def owner(provider_id) = GymUser.owner.current.find_by(provider_id: provider_id)

      # Whether clients may see and book this coach for this sport id (nil coach = the owner): the database's own answer, which the Node
      # API asks too.
      def takes_clients?(provider_id:, coach_id:, sport:)
        rows("SELECT coach_takes_clients(CAST(:provider AS uuid), CAST(:coach AS uuid), CAST(:sport AS uuid)) AS open",
             provider: provider_id, coach: coach_id, sport: sport).first["open"] == true
      end
    end
  end
end
