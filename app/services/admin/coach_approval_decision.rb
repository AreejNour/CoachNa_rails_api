module Admin
  # The team's decision on an academy's coach and on each of their cards. While the coach waits, marks on cards tell
  # nobody: the decision on the coach is the one message. For an approved coach, the mark on a card is the message.
  module CoachApprovalDecision
    class Error < StandardError; end

    Approval = ProviderApp::CoachApproval
    Events = ProviderApp::CoachApprovalEvents

    class << self
      def approve!(coach:, admin:)
        decide!(coach) do
          raise Error, "This coach is already approved." if coach.approval_status == "approved"
          raise Error, "Approve both cards first." unless Approval.cards_approved?(coach)

          coach.update!(approval_status: "approved", approval_reason: nil, approval_decided_at: Time.current, approval_decided_by: admin.id)
          Events.approved!(coach)
        end
      end

      # Also takes back an approval: clients can't book them any more, and booked sessions stay.
      def reject!(coach:, admin:, reason:)
        text = reason!(reason)
        decide!(coach) do
          raise Error, "This coach is already rejected." if coach.approval_status == "rejected"

          coach.update!(approval_status: "rejected", approval_reason: text, approval_decided_at: Time.current, approval_decided_by: admin.id)
          Events.rejected!(coach, text)
        end
      end

      def approve_card!(coach:, card:, admin:)
        old = []
        decide!(coach) do
          card.reload
          raise Error, "This card was already decided." unless card.status == "waiting"

          had_all = Approval.cards_approved?(coach)
          old = coach.coach_cards.where(kind: card.kind, status: "approved").to_a
          old.each(&:destroy!)
          card.update!(status: "approved", rejection_reason: nil, decided_at: Time.current, decided_by: admin.id)
          coach.coach_cards.reset
          Events.cards_ready!(coach) if coach.approval_status == "approved" && !had_all && Approval.cards_approved?(coach)
        end
        old.each { Admin::BannerImage.delete(_1.image_key) }
      end

      def reject_card!(coach:, card:, admin:, reason:)
        text = reason!(reason)
        decide!(coach) do
          card.reload
          raise Error, "This card was already decided." unless card.status == "waiting"

          card.update!(status: "rejected", rejection_reason: text, decided_at: Time.current, decided_by: admin.id)
          Events.card_rejected!(coach, card) if coach.approval_status == "approved"
        end
      end

      # What to write to the owner when cards were rejected: their reasons, each with its card.
      def suggested_reason(coach)
        Approval.cards(coach).filter_map { |c| c[:open] }.select { _1.status == "rejected" }
                .map { "#{Events::CARD[_1.kind][:en].upcase_first}: #{_1.rejection_reason}" }.join("\n")
      end

      private

      def decide!(coach)
        coach.with_lock do
          raise Error, "This coach was removed." if coach.status == "removed"

          coach.coach_cards.reset
          yield
        end
        coach
      rescue ActiveRecord::RecordNotFound
        raise Error, "The owner replaced this card. Look at the new one."
      end

      def reason!(value)
        text = Admin::ReasonText.clean(value)
        raise Error, "Write a reason, so the owner knows what to fix." if text.empty?
        raise Error, "The reason must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(text)

        text
      end
    end
  end
end
