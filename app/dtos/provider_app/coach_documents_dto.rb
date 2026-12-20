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
    CoachDocuments = Data.define(:entries) do
      def complete? = entries.all?(&:sent?)
      # For one sport, or for all the coach teaches.
      def approved?(sport = nil) = waiting_for(sport).empty?
      # What still keeps clients away.
      def waiting_for(sport = nil) = entries.select { _1.approved.nil? && (sport.nil? || _1.document.sport == sport) }
      def entry(document_id) = entries.find { _1.document.id == document_id }
      def file(id) = entries.flat_map(&:files).find { _1.id == id }
      def entry_of(file_id) = entries.find { |entry| entry.files.any? { _1.id == file_id } }
      def to_check? = entries.any? { _1.open&.status == "waiting" }

      # As it will be once this file is saved.
      def with(document_id, approved:, open:)
        CoachDocuments.new(entries: entries.map { _1.document.id == document_id ? _1.with(approved: approved, open: open) : _1 })
      end
    end

    def self.load(coaches) = new(coaches: coaches, loaded: CoachDocumentsContext.load(coaches: coaches))

    # `loaded`: from CoachDocumentsContext. The coaches come with their provider.
    def initialize(coaches:, loaded:)
      files = loaded.files.group_by { [ _1.gym_user_id, _1.sport_document_id ] }
      @by_coach = coaches.to_h do |coach|
        asked = loaded.documents.select { CoachDocumentsDto.sports(coach).include?(_1.sport) }
        [ coach.id, CoachDocuments.new(entries: asked.map { entry(_1, files.fetch([ coach.id, _1.id ], [])) }) ]
      end
    end

    def for(coach) = @by_coach.fetch(coach.id)

    # What a coach teaches here: the academy's one sport when it has one, else their own.
    def self.sports(coach) = coach.provider.sports.presence || coach.sports

    private

    def entry(document, files)
      approved, open = files.partition { _1.status == "approved" }
      Entry.new(document: document, approved: approved.first, open: open.first)
    end
  end
end
