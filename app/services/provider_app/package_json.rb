module ProviderApp
  # Serialises a ProviderPackage to a camelCase hash for the API response.
  module PackageJson
    # fit: a PackageFit::Result to show; omitted, it is worked out (pass context: to share the
    # provider's PackageFit.context between packages).
    def self.call(package, provider:, fit: nil, context: nil)
      fit ||= fit_for(package, provider, context)
      {
        id:             package.id,
        name:           package.name,
        durationDays:   package.duration_days,
        pricePiastres:  package.price_piastres,
        sessionCount:   package.session_count,
        bookingType:    package.booking_type,
        partySize:      package.party_size,
        sport:          package.sport_key,
        branchId:       package.branch_id,
        archived:       package.archived_at.present?,
        fit:            fit_json(fit)
      }
    end

    def self.fit_for(package, provider, context)
      return nil if package.session_count.nil? || provider.kind == "gym"

      ProviderApp::PackageFit.call(provider: provider, session_count: package.session_count,
                                   booking_type: package.booking_type, duration_days: package.duration_days,
                                   sport: package.sport_id, context: context,
                                   branch_id: package.branch_id)
    end
    private_class_method :fit_for

    def self.fit_json(fit)
      return nil unless fit

      { status: fit.status.to_s, branches: fit.branches, noTimesBranches: fit.no_times_branches }
    end
    private_class_method :fit_json
  end
end
