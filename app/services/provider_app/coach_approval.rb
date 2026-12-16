module ProviderApp
  # Where an academy's coach stands with CoachNa: the approval itself, and the cards their sports ask for. Whether clients
  # can see and book them is the database function coach_takes_clients (Node migration 0102), which the Node API asks too.
  module CoachApproval
    # Sport => the cards it asks for. Another sport's cards are one more line here, and in that function.
    CARDS = { "swimming" => %w[lifeguard swim_instructor] }.freeze
    PREFIX = "coach-cards".freeze
    MIN_WIDTH = 500
    # The owner may fix a coach in these, also while the academy itself is reviewed.
    OPEN_STATUSES = %w[incomplete pending_review approved].freeze

    class << self
      def needed_kinds(coach)
        sports = coach.provider.sports.presence || coach.sports
        CARDS.slice(*sports).values.flatten.uniq
      end

      # [{ kind:, approved: CoachCard | nil, open: CoachCard | nil }] for each card asked for.
      def cards(coach)
        rows = coach.coach_cards.to_a
        needed_kinds(coach).map do |kind|
          mine = rows.select { _1.kind == kind }
          { kind: kind, approved: mine.find { _1.status == "approved" }, open: mine.find { _1.status != "approved" } }
        end
      end

      # Nothing left for the owner to add: every card is approved or waiting for CoachNa.
      def complete?(coach) = cards(coach).all? { |c| c[:open] ? c[:open].status == "waiting" || c[:approved] : c[:approved] }
      def cards_approved?(coach) = cards(coach).all? { _1[:approved] }

      # For the owner's app. A card's status is what matters now: the new one's, else the approved one's, else "missing".
      def json(coach)
        {
          status: coach.approval_status,
          reason: coach.approval_status == "rejected" ? coach.approval_reason : nil,
          complete: complete?(coach),
          cards: cards(coach).map do |c|
            shown = c[:open] || c[:approved]
            { kind: c[:kind], id: shown&.id, status: shown&.status || "missing", reason: shown&.rejection_reason, hasApproved: c[:approved].present? }
          end
        }
      end

      # nil coach_id = the owner.
      def takes_clients?(provider, coach_id, sport)
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT coach_takes_clients(CAST(? AS uuid), CAST(? AS uuid), CAST(? AS text))", provider.id, coach_id, sport ])
        ActiveRecord::Base.connection.select_value(sql) == true
      end

      # The owner's photo waits for CoachNa; the team's own (+by_admin+) is approved at once. Raises Admin::BannerImage::Invalid.
      def add_card!(coach, kind, file, by_admin: nil)
        CoachApp::Input.invalid!(:kind) unless needed_kinds(coach).include?(kind)

        mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
        stored = Admin::BannerImage.store!(file, mime, prefix: PREFIX)
        old = []
        card = coach.with_lock do
          was_complete = complete?(coach)
          had_all = cards_approved?(coach)
          old = coach.coach_cards.where(kind: kind).then { by_admin ? _1 : _1.where.not(status: "approved") }.to_a
          old.each(&:destroy!)
          row = coach.coach_cards.create!(kind: kind, image_key: stored[:key], image_mime: stored[:mime], status: by_admin ? "approved" : "waiting",
                                          decided_at: (Time.current if by_admin), decided_by: by_admin&.id)
          coach.coach_cards.reset
          # It is CoachNa's turn from now, not from when the coach was added.
          coach.update!(approval_waiting_since: Time.current) if by_admin.nil? && (coach.approval_status == "approved" || (!was_complete && complete?(coach)))
          CoachApprovalEvents.cards_ready!(coach) if coach.approval_status == "approved" && !had_all && cards_approved?(coach)
          row
        end
        old.each { Admin::BannerImage.delete(_1.image_key) }
        card
      rescue StandardError
        Admin::BannerImage.delete(stored[:key]) if stored && card.nil?
        raise
      end

      # A rejected coach goes back to CoachNa once what was asked for is there.
      def send_again!(coach)
        coach.with_lock do
          raise ApiError.new(409, "coach not rejected") unless coach.approval_status == "rejected"
          raise ApiError.new(409, "cards missing") unless complete?(coach)

          coach.update!(approval_status: "waiting", approval_reason: nil, approval_waiting_since: Time.current)
        end
        coach
      end

      # Someone new on a number that was here before starts again, with none of the old cards. Returns their photos, for
      # the caller to delete once the change is saved.
      def start_over!(coach)
        keys = coach.coach_cards.pluck(:image_key)
        coach.coach_cards.destroy_all
        coach.assign_attributes(approval_status: "waiting", approval_reason: nil, approval_decided_at: nil, approval_decided_by: nil, approval_waiting_since: Time.current)
        keys
      end
    end
  end
end
