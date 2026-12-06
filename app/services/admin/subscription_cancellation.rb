module Admin
  # Ends a coach subscription now on the admin's say-so: status `cancelled`, so access and the chat
  # (open only while `active`) stop. A subscription that is no longer current (ended, cancelled,
  # payment failed, checkout never paid) is left as it is.
  module SubscriptionCancellation
    # Mirrors coaches_api CURRENT_STATUSES (src/db/schema/subscriptions.ts).
    CURRENT_STATUSES = %w[pending_payment awaiting_questionnaire awaiting_plan active].freeze

    # True when this call cancelled it. Locks the row so a concurrent change can't be overwritten.
    def self.cancel!(subscription)
      return false unless subscription

      subscription.with_lock do
        next false unless CURRENT_STATUSES.include?(subscription.status)

        subscription.update!(status: "cancelled")
        true
      end
    end
  end
end
