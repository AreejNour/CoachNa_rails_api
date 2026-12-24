# Query shape: two plain queries, the documents and then the files. Approved by the project owner 2026-12-20
# (docs/superpowers/plans/2026-12-20-sport-documents-step-1.md). `sport_documents` is read whole: it is tiny, and Postgres prefers that
# to its index. Sports table (Node 0116): the documents join `sports` in the outer SELECT. Approved (D1, 2026-12-21).
# The third query, the coaches' own sports: each coach looked up by id (unnest ... LATERAL ... OFFSET 0), so coach_sports is
# never read whole. Approved 2026-12-22 (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 3).
# A3 (2026-12-23): the third query also gives an owner the academy's sports (provider_sports), and per (coach, sport) the
# academy's saved mark and the holder of an uploaded set, each looked up by key (provider_sports_pkey, index_gym_users_on_provider_id).
# Still three queries.
module ProviderApp
  # The documents CoachNa requires of academy coaches, and what these coaches sent.
  class CoachDocumentsContext < ApplicationContext
    # `documents`: each with its sport. `files`: rows of sport_document_files, each with its version (`row_version`, xmin).
    # `taught`: each coach's own sport ids (coach_sports; for the owner also the academy's list, A3); a coach with none is missing.
    # `sets`: { coach id => { sport id => { approved:, holder_id: } } }: the academy's set of that sport (A3).
    Loaded = Data.define(:documents, :files, :taught, :sets) do
      def initialize(documents:, files:, taught:, sets: {}) = super
    end

    DOCUMENTS_SQL = <<~SQL.freeze
      SELECT d.*, to_jsonb(s) AS sport_row FROM sport_documents d JOIN sports s ON s.id = d.sport_id
      WHERE d.archived_at IS NULL AND d.from_academy_coach ORDER BY d.created_at, d.id
    SQL
    FILES_SQL = <<~SQL.freeze
      SELECT *, xmin::text AS row_version FROM sport_document_files WHERE gym_user_id = ANY (CAST(:coaches AS uuid[]))
    SQL
    # A3: the owner may send documents for any sport the academy offers. `approved`: the saved mark. `holder_id`: who holds the
    # set uploaded (SQL academy_set_holder: a file of every document that is not only rejected, by the holder rule), the owner first.
    TAUGHT_AND_SETS_SQL = <<~SQL.freeze
      SELECT t.gym_user_id, t.sport_id, academy_set_holder(u.provider_id, t.sport_id) AS holder_id,
             (SELECT ps.documents_approved FROM provider_sports ps WHERE ps.provider_id = u.provider_id AND ps.sport_id = t.sport_id) AS approved
      FROM unnest(CAST(:coaches AS uuid[])) c(id)
      CROSS JOIN LATERAL (SELECT * FROM gym_users WHERE id = c.id OFFSET 0) u
      CROSS JOIN LATERAL (SELECT u.id AS gym_user_id, sport_id FROM coach_sports WHERE gym_user_id = u.id
                          UNION SELECT u.id, sport_id FROM provider_sports WHERE provider_id = u.provider_id AND u.is_owner OFFSET 0) t
    SQL

    class << self
      # The documents of every sport, and the files and own sports of these coaches.
      def load(coaches:)
        ids = uuid_list(coaches.map(&:id))
        taught = rows(TAUGHT_AND_SETS_SQL, coaches: ids).group_by { _1["gym_user_id"] }
        Loaded.new(documents: documents, files: rows(FILES_SQL, coaches: ids).map { SportDocumentFile.instantiate(_1) },
                   taught: taught.transform_values { |list| list.map { _1["sport_id"] } },
                   sets: taught.transform_values { |list| list.to_h { [ _1["sport_id"], { approved: _1["approved"] == true, holder_id: _1["holder_id"] } ] } })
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

      # Whether clients may see and book this coach for this sport id (nil coach: the academy can serve the sport, A4): the database's own answer, which the Node
      # API asks too.
      def takes_clients?(provider_id:, coach_id:, sport:)
        rows("SELECT coach_takes_clients(CAST(:provider AS uuid), CAST(:coach AS uuid), CAST(:sport AS uuid)) AS open",
             provider: provider_id, coach: coach_id, sport: sport).first["open"] == true
      end
    end
  end
end
