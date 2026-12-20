module ProviderApp
  # Who is in a session, booked or still paying, and a single session's purchase that follows it to a new time. Moving a session is
  # MoveSessionOrchestrator.
  module MoveClients
    HOLDING = %w[booked pending_payment].freeze

    module_function

    def bookings(slot) = slot.bookings.where(status: HOLDING).includes(:client, :child).order(:created_at, :id)

    # A single session's purchase ends with its session, so it follows the session to a new time: otherwise it
    # would count as over while the client still has to come. Packages keep their own end.
    def extend_single!(subscription_ids, ends_at)
      Subscription.where(id: subscription_ids, partner_type: "training", provider_package_id: nil).order(:id).lock.each do |sub|
        sub.ends_at = ends_at
        sub.status = "active" if sub.status == "ended" && ends_at > Time.current
        sub.save!
      end
    end
  end
end
