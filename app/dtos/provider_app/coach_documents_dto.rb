module ProviderApp
  # Which sport documents each of these coaches must send, and where each one stands.
  class CoachDocumentsDto
    # One document asked for. `approved`, `open`: the files, or nil.
    Entry = Data.define(:document, :approved, :open) do
      # The one that matters now: the new one, else the approved one.
      def shown = open || approved
      def status = shown&.status || "missing"
      # Nothing left for the owner to add: approved, or waiting for CoachNa. A refused new file takes nothing from the approved one.
      def sent? = !approved.nil? || open&.status == "waiting"
      def files = [ open, approved ].compact
    end

    # One coach's documents, in the order they were added to the list.
    # `sets`: { sport id => { approved:, holder_id: } }, the academy's set of each sport the coach is asked for (A3).
    CoachDocuments = Data.define(:entries, :sets) do
      def initialize(entries:, sets: {}) = super
      def complete? = entries.all?(&:sent?)
      # For one sport id, or for all the coach teaches.
      def approved?(sport_id = nil) = waiting_for(sport_id).empty?
      # What still keeps clients away.
      def waiting_for(sport_id = nil) = entries.select { _1.approved.nil? && (sport_id.nil? || _1.document.sport_id == sport_id) }
      def entry(document_id) = entries.find { _1.document.id == document_id }
      def file(id) = entries.flat_map(&:files).find { _1.id == id }
      def entry_of(file_id) = entries.find { |entry| entry.files.any? { _1.id == file_id } }
      def to_check? = entries.any? { _1.open&.status == "waiting" }

      # As it will be once this file is saved.
      def with(document_id, approved:, open:)
        CoachDocuments.new(entries: entries.map { _1.document.id == document_id ? _1.with(approved: approved, open: open) : _1 }, sets: sets)
      end
    end

    def self.load(coaches) = new(coaches: coaches, loaded: CoachDocumentsContext.load(coaches: coaches))

    # `loaded`: from CoachDocumentsContext. An academy coach is asked only for the documents of their own sports (coach_sports),
    # never of the academy's other ones (sports table design, rule 1); the owner for those of every sport the academy offers (A3).
    def initialize(coaches:, loaded:)
      files = loaded.files.group_by { [ _1.gym_user_id, _1.sport_document_id ] }
      @by_coach = coaches.to_h do |coach|
        taught = loaded.taught.fetch(coach.id, [])
        asked = loaded.documents.select { taught.include?(_1.sport_id) }
        [ coach.id, CoachDocuments.new(entries: asked.map { entry(_1, files.fetch([ coach.id, _1.id ], [])) }, sets: loaded.sets.fetch(coach.id, {})) ]
      end
    end

    def for(coach) = @by_coach.fetch(coach.id)

    private

    def entry(document, files)
      approved, open = files.partition { _1.status == "approved" }
      Entry.new(document: document, approved: approved.first, open: open.first)
    end
  end
end
