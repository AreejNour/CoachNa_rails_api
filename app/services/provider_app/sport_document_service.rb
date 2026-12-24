module ProviderApp
  # What a file sent for a sport document, or the team's decision on one, changes.
  class SportDocumentService
    # The owner may put things right in these, also while CoachNa reviews the academy.
    OPEN_STATUSES = %w[incomplete pending_review approved].freeze

    # `document`: the one it is about. `gone`: files that make room. `added`: the new file's status, or nil. `decided`: the file that gets
    # `status` and `reason`, or nil. `waits_again`: it is CoachNa's turn from now. `opened`: the Sport whose set this coach now holds in
    # full and did not before, at an approved academy: it may have opened the academy's sport (A3: the writer's refresh of the saved
    # mark decides, and the owner hears it only then); nil otherwise.
    Change = Data.define(:document, :gone, :added, :decided, :status, :reason, :waits_again, :opened) do
      def initialize(added: nil, decided: nil, status: nil, reason: nil, waits_again: false, opened: nil, **) = super
    end

    # Whether clients may see and book this coach for this sport id; nil coach: the academy can serve it (A4). Used on its own, so it reads by itself.
    def self.takes_clients?(provider, coach_id, sport) = CoachDocumentsContext.takes_clients?(provider_id: provider.id, coach_id: coach_id, sport: sport)

    # `documents`: the coach's, from CoachDocumentsDto#for.
    def initialize(coach, documents) = (@coach, @documents = coach, documents)

    # The owner's file waits beside the approved one. The team's own is approved at once, in place of both.
    def add(document_id, by_team:)
      entry = @documents.entry(document_id)
      after = @documents.with(document_id, approved: by_team ? Sent.new("approved") : entry.approved, open: by_team ? nil : Sent.new("waiting"))
      Change.new(document: entry.document, gone: by_team ? entry.files : [ entry.open ].compact, added: by_team ? "approved" : "waiting",
                 # A3: a waiting coach is already the team's to check, documents or not; an approved one's new file is again.
                 waits_again: !by_team && @coach.approval_status == "approved",
                 opened: opened(entry, after))
    end

    # It takes the place of the approved one.
    def approve(file)
      entry = @documents.entry_of(file.id)
      after = @documents.with(entry.document.id, approved: file, open: nil)
      Change.new(document: entry.document, gone: [ entry.approved ].compact, decided: file, status: "approved", opened: opened(entry, after))
    end

    # Also takes back an approval. With a newer file beside it there is no room for two refused ones: the old one goes.
    def reject(file, reason)
      entry = @documents.entry_of(file.id)
      return Change.new(document: entry.document, gone: [ file ], reason: reason) if file.status == "approved" && entry.open

      Change.new(document: entry.document, gone: [], decided: file, status: "rejected", reason: reason)
    end

    # The new file, before it has a row.
    Sent = Data.define(:status)
    private_constant :Sent

    private

    # The Sport (loaded with its document), for the notice's name; the writer's refresh decides. Any coach who isn't rejected may hold
    # the academy's set (A3), so a waiting coach's last card can open it.
    def opened(entry, after)
      sport_id = entry.document.sport_id
      return unless @coach.approval_status != "rejected" && @coach.provider.status == "approved"

      entry.document.sport if !@documents.approved?(sport_id) && after.approved?(sport_id)
    end
  end
end
