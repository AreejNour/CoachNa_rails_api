module ProviderApp
  # What an academy's owner hears about Tamareeno's decisions on their coaches and the documents: notification requests for Notify
  # (OwnerNoticeMapper turns them into rows). The words are in Node's src/notify/catalog/places.ts; names are read when it is sent.
  # Nil when the academy has no owner to tell.
  class CoachNoticeService
    # Emailed too, when the owner has an address.
    CHANNELS = %w[in_app push email].freeze
    # What an approved coach still needs before clients can book (Admin::CoachApprovalDecision#standing).
    STANDINGS = %i[academy_waits no_times gaps open].freeze

    def initialize(coach, owner:) = (@coach, @owner = coach, owner)

    # `standing`: one of STANDINGS.
    def approved(standing)
      raise KeyError, "unknown standing #{standing.inspect}" unless STANDINGS.include?(standing)

      request("academy_coach.approved", { gymUserId: @coach.id }, standing: standing.to_s)
    end

    def rejected(reason) = request("academy_coach.rejected", { gymUserId: @coach.id }, reason: reason)

    # An approved coach's last missing document of a sport. `document`: the sport document whose file did it; its sport opened.
    def sport_opened(document) = request("academy_coach.sport_opened", { sportDocumentId: document.id, gymUserId: @coach.id })

    def file_rejected(document, reason) = request("academy_coach.file_rejected", { sportDocumentId: document.id, gymUserId: @coach.id }, reason: reason)

    # Admin asks a sport for a new document: to each owner of an academy with that sport in its list. `document`: its new row.
    def self.document_added(owner, document)
      { type: "sport_document.added", channels: %w[in_app push], to: { type: "provider", id: owner.id }, refs: { sportDocumentId: document[:id] }, facts: {} }
    end

    private

    def request(type, refs, **facts)
      return if @owner.nil?

      { type: type, channels: CHANNELS, to: { type: "provider", id: @owner.id }, refs: refs, facts: facts }
    end
  end
end
