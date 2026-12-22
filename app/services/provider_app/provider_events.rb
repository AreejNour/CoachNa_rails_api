module ProviderApp
  # Tells a provider's owner about the team's decisions through the notification service (Notify): the in-app row (none for a gym),
  # the push to the owner's gym user, and for a decision the email. The words are in Node's src/notify/catalog/places.ts. Call inside
  # the transaction that makes the change: the request commits with it and is sent after the commit.
  module ProviderEvents
    EVENTS = %i[approved needs_changes rejected suspended reactivated deactivated].freeze

    # `reason`: what the team wrote. Approved and still hidden from clients: what is missing, as it is now (never for a gym).
    def self.notify_owner!(provider, event, reason: nil)
      raise ArgumentError, "unknown provider event #{event.inspect}" unless EVENTS.include?(event)

      owner = provider.gym_users.find_by(is_owner: true)
      return if owner.nil?

      gaps = event == :approved && provider.kind != "gym" ? Admin::ProviderGoLive.missing(provider) : []
      Notify.call!(type: "place.#{event}", channels: %w[in_app push email], to: { type: "provider", id: owner.id },
                   refs: { providerId: provider.id }, facts: { reason: reason, missing: gaps.presence }.compact)
    end

    # The team rejected one of their documents. The words are the nutrition coach's.
    def self.document_needs_replacement_push!(provider)
      owner = provider.gym_users.find_by(is_owner: true)
      return if owner.nil?

      Notify.call!(type: "place.document_rejected", channels: %w[in_app push], to: { type: "provider", id: owner.id },
                   refs: { providerId: provider.id })
    end
  end
end
