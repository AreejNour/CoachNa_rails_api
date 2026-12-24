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

    # A3: rejecting a coach with booked sessions ahead: they stay with the coach, and the owner is told which, to give them to
    # someone else. Until Node has its own words for it (notification_types.json and places.ts are another session's unsaved
    # files), the list is added to the reason, in both languages, within the reason's 1000 characters.
    SESSIONS_INTRO = "Their booked sessions stay with them. Give them to someone else: / حصصه المحجوزة باقية معه. أعطها لمدرب آخر:".freeze

    def rejected_with_sessions(reason, sessions)
      return rejected(reason) if sessions.empty?

      lines = sessions.map { |s| "- #{s.starts_at.in_time_zone(PromoCode::TIME_ZONE).strftime('%a %-d %b, %H:%M')}#{", #{s.branch.name}" if s.branch}" }
      text = "#{reason}\n\n#{SESSIONS_INTRO}"
      lines.each_with_index do |line, i|
        more = "\n… +#{lines.size - i}"
        break text += more if (text + "\n" + line).size > 1000 - more.size

        text += "\n#{line}"
      end
      rejected(text)
    end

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
