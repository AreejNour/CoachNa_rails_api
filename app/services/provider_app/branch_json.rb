module ProviderApp
  # Serialises a Branch to a camelCase hash for the API response.
  module BranchJson
    def self.call(branch)
      {
        id:           branch.id,
        name:         branch.name,
        genderPolicy: branch.gender_policy,
        description:  branch.description,
        location:     location(branch),
        governorate:  branch.governorate,
        area:         branch.area,
        street:       branch.street,
        building:     branch.building,
        floor:        branch.floor,
        landmark:     branch.landmark,
        directions:   branch.directions,
        whatToBring:  branch.what_to_bring,
        poolFeatures: branch.pool_features,
        poolNote:     branch.pool_note,
        workingHours: branch.working_hours,
        sessionMinutes: branch.session_minutes,
        status:       branch.status,
        # Packages per branch: this branch's own single-session prices (used when packages_by is "branch").
        singlePrices: { groupPiastres: branch.single_group_price_piastres, privatePiastres: branch.single_private_price_piastres }
      }
    end

    def self.location(branch)
      return nil unless branch.latitude && branch.longitude

      { lat: branch.latitude, lng: branch.longitude }
    end
    private_class_method :location
  end
end
