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
        # The owner asked to delete the account; it goes once clients have used what they paid for (GET /provider/me/deletion).
        deletionRequestedAt: provider.deletion_requested_at&.iso8601,
        sports: sports(provider),
        audience: provider.audience, audiences: provider.audiences,
        peopleOfDetermination: provider.people_of_determination,
        childAges: provider.child_ages,
        singlePrices: single_prices(provider),
        cancelRules: CancelRules.json(provider),
        # The academy's own words; `description` below is its first branch's.
        about: provider.about,
        # For the owner and CoachNa only.
        socialLinks: (SocialLinks.json(provider) if provider.kind == "academy"),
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

    # What a signed-in member gets: an academy coach (not the owner) sees only the academy's name,
    # kind, status and sports ΓÇö never its commission, review notes or the owner's contact details.
    def self.for_member(provider, user)
      return call(provider) if user.is_owner || provider.kind != "academy"

      { id: provider.id, kind: provider.kind, name: provider.name, status: provider.status, sports: sports(provider),
        audience: provider.audience, audiences: provider.audiences, peopleOfDetermination: provider.people_of_determination,
        childAges: provider.child_ages }
    end

    # TEMPORARY (remove in sports step 3, docs/temporary-code-to-remove.md row 22): the shipped coach app offers the
    # place's sports whenever this list is non-empty, so an academy keeps the old meaning, [] (its coaches pick from
    # every sport), even with its own list. Private coaches get their one sport; gyms what they have.
    def self.sports(provider)
      provider.kind == "academy" ? [] : provider.sport_keys
    end

    # What one session costs without a package, in piastres; nil = not offered.
    def self.single_prices(provider)
      { groupPiastres: provider.single_group_price_piastres, privatePiastres: provider.single_private_price_piastres }
    end

    def self.location(branch)
      return nil unless branch&.latitude && branch&.longitude

      { lat: branch.latitude, lng: branch.longitude }
    end
    private_class_method :location
  end
end
