module ProviderApp
  # Serialises a ProviderPackage to a camelCase hash for the API response.
  module PackageJson
    def self.call(package)
      {
        id:             package.id,
        name:           package.name,
        durationDays:   package.duration_days,
        pricePiastres:  package.price_piastres,
        sessionCount:   package.session_count,
        bookingType:    package.booking_type,
        partySize:      package.party_size,
        archived:       package.archived_at.present?
      }
    end
  end
end
