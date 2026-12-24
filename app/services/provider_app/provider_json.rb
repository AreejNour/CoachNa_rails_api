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
        sports: provider.sport_keys,
        audience: provider.audience, audiences: provider.audiences,
        peopleOfDetermination: provider.people_of_determination,
        # B: the children's age ranges and what each may book (AgeRulesContext.rules).
        ageRules: AgeRulesContext.rules(provider.id),
        # D2: up to what age a boy may join the place's women-only sessions and a girl its men-only ones; nil = none.
        childrenOtherGenderMaxAge: AgeRules.other_gender_max_age(provider),
        singlePrices: single_prices(provider),
        cancelRules: CancelRules.json(provider),
        # A1: false when the academy hides its coaches from clients.
        showCoaches: !provider.coaches_hidden?,
        # A4: who the timetable belongs to: "coach", "branch" or "academy".
        scheduleBy: provider.schedule_by,
        packagesBy: provider.packages_by,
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

      { id: provider.id, kind: provider.kind, name: provider.name, status: provider.status, sports: provider.sport_keys,
        audience: provider.audience, audiences: provider.audiences, peopleOfDetermination: provider.people_of_determination,
        ageRules: AgeRulesContext.rules(provider.id) }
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
