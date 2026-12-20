# Query shape: two plain queries, the documents and then the files. Approved by the project owner 2026-12-20
# (docs/superpowers/plans/2026-12-20-sport-documents-step-1.md). `sport_documents` is read whole: it is tiny, and Postgres prefers that
# to its index.
module ProviderApp
  # The documents CoachNa requires of academy coaches, and what these coaches sent.
  class CoachDocumentsContext < ApplicationContext
    # `files`: rows of sport_document_files, each with its version (`row_version`, xmin).
    Loaded = Data.define(:documents, :files)

    DOCUMENTS_SQL = <<~SQL.freeze
      SELECT * FROM sport_documents WHERE archived_at IS NULL AND from_academy_coach ORDER BY created_at, id
    SQL
    FILES_SQL = <<~SQL.freeze
      SELECT *, xmin::text AS row_version FROM sport_document_files WHERE gym_user_id = ANY (CAST(:coaches AS uuid[]))
    SQL

    class << self
      # The documents of every sport, and the files of these coaches.
      def load(coaches:)
        Loaded.new(documents: documents, files: rows(FILES_SQL, coaches: uuid_list(coaches.map(&:id))).map { SportDocumentFile.instantiate(_1) })
      end

      def documents = rows(DOCUMENTS_SQL).map { SportDocument.instantiate(_1) }

      # The academy's owner, or nil.
      def owner(provider_id) = GymUser.owner.current.find_by(provider_id: provider_id)

      # Whether clients may see and book this coach for this sport (nil coach = the owner): the database's own answer, which the Node
      # API asks too.
      def takes_clients?(provider_id:, coach_id:, sport:)
        rows("SELECT coach_takes_clients(CAST(:provider AS uuid), CAST(:coach AS uuid), CAST(:sport AS text)) AS open",
             provider: provider_id, coach: coach_id, sport: sport).first["open"] == true
      end
    end
  end
end
