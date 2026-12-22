module ProviderApp
  # Notices for academy owners as rows: one notification request each (Notify), saved with CoachApp::Outbox.save_all! in the
  # caller's transaction. The notification service writes the in-app row and sends the push and the email.
  class OwnerNoticeMapper
    Rows = Data.define(:notifications, :messages)

    class << self
      # `notices`: requests from CoachNoticeService. Nil (no owner) is left out.
      def call(notices, now:)
        # Each a moment after the one before, so they keep their order.
        Rows.new(notifications: [], messages: notices.compact.map.with_index { |request, i| Notify.row(**request, at: now + Rational(i, 1_000_000)) })
      end
    end
  end
end
