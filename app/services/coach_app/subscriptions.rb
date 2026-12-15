module CoachApp
  # The one rule for which of a coach's subscriptions the coach app may reach. An unpaid
  # subscription (not yet paid, or failed) does not exist for the coach.
  module Subscriptions
    # checkout_open: the card form was opened, nothing submitted or paid. pending_payment: awaiting
    # Paymob. payment_failed: an attempt that never became a client.
    UNPAID_STATUSES = %w[checkout_open pending_payment payment_failed].freeze

    def self.visible_to_coach(coach)
      coach.subscriptions.where.not(status: UNPAID_STATUSES)
    end

    # The coach's clients now: still running, and inside their time.
    def self.current(coach)
      coach.subscriptions.where(status: Subscription::RUNNING_STATUSES).not_over
    end

    # A former client: ended, cancelled, or out of time. The coach keeps the name and the past plan, nothing
    # about the client's health, answers or meals.
    def self.former?(subscription)
      !Subscription::RUNNING_STATUSES.include?(subscription.status) || subscription.over?
    end

    # What only a current client's coach may see (404, as for someone else's client).
    def self.current_or_404!(coach, subscription_id)
      subscription = visible_to_coach(coach).find_by(id: subscription_id)
      raise ApiError.new(404, "client not found") if subscription.nil? || former?(subscription)

      subscription
    end
  end
end
