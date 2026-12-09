module ProviderApp
  # The provider as the API shows it. Fields are listed one by one so a new column, or the password
  # hash or commission, can never reach a response by accident.
  # phone/email/phoneVerifiedAt are sourced from the owner GymUser (nil-safe).
  # genderPolicy/description/location/workingHours are sourced from the first Branch (nil-safe).
  module ProviderJson
    def self.call(provider)
      owner  = provider.owner
      branch = provider.branch
      {
        id: provider.id,
        kind: provider.kind,
        name: provider.name,
        phone: owner&.phone,
        email: owner&.email,
        status: provider.status,
        sports: provider.sports,
        genderPolicy: branch&.gender_policy,
        description: branch&.description,
        location: location(branch),
        workingHours: branch&.working_hours,
        rejectionReason: provider.rejection_reason,
        commissionPercent: provider.commission_percent&.to_f,
        phoneVerifiedAt: owner&.phone_verified_at&.iso8601(3),
        profileSubmittedAt: provider.profile_submitted_at&.iso8601(3)
      }
    end

    def self.location(branch)
      return nil unless branch&.latitude && branch&.longitude

      { lat: branch.latitude, lng: branch.longitude }
    end
    private_class_method :location
  end
end
