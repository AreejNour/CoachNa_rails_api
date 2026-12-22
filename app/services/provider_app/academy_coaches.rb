module ProviderApp
  # An academy's coaches: add (invited, no password until they activate), edit, remove. The one place
  # these rules live, shared by the provider API and the admin panel. Callers check who may do it
  # (academy owner / admin) and that the provider is editable; this applies the rules.
  module AcademyCoaches
    NAME_MAX = 100
    KEEP = :keep

    class << self
      # +phone+ is already E.164; +branch_ids+ is nil (the default) or raw ids, checked by CoachBranches.parse.
      # +details+: see CoachDetails.attributes.
      def add!(provider, name:, phone:, sports:, branch_ids: nil, details: {})
        name   = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(name.to_s, max: NAME_MAX) }
        sports = CoachApp::Input.field(:sports) { coach_sports(provider, sports) }
        CoachApp::Input.field(:sports) { CoachApp::Input.invalid! } if sports.empty?
        branch_ids = CoachApp::Input.field(:branches) { CoachBranches.parse(branch_ids, provider: provider) } unless branch_ids.nil?
        details = CoachApp::Input.field(:details) { CoachDetails.attributes(details) }
        # Clients choose by it, so a coach is never added without it.
        CoachApp::Input.field(:gender) { CoachApp::Input.invalid! } if details[:gender].nil?

        # A removed member comes back, and an invited one of the SAME academy is re-invited (update + resend,
        # e.g. the first SMS was lost). Any other holder of the phone (active member, another provider, a
        # nutrition coach) is a 409.
        coach = provider.gym_users.find_by(phone: phone, status: %w[removed invited])
        raise ApiError.new(409, "phone already registered") if coach.nil? && phone_taken?(phone)

        old_files = []
        coach ||= provider.gym_users.new(phone: phone, approval_status: "waiting")
        SessionSport.changing!(provider) do
          # The number may belong to someone else by now: the old email must not reset their password, nor
          # the old details describe them.
          if coach.status == "removed"
            coach.assign_attributes(email: nil, gender: nil, coaching_since: nil, languages: [])
            old_files = start_over!(coach)
          end
          coach.update!(name: name, status: "invited", password_hash: nil, coaches: true, is_owner: false, **details)
          save_sports!(provider, coach, sports)
          CoachBranches.assign!(coach, branch_ids.presence || default_branch_ids(provider), provider: provider, keep_busy: true)
          # Queued with the add (never for a rolled-back one); the Node worker sends it by WhatsApp (Task 19).
          invite!(coach)
        end
        old_files.each { Admin::BannerImage.delete(_1) }
        # The invite is queued: it goes out with retries, and a failure shows in the outbox row and the worker's log.
        coach.invite_sms_sent = true
        coach
      rescue ActiveRecord::RecordNotUnique
        raise ApiError.new(409, "phone already registered")
      end

      # Every argument defaults to :keep ("not given"); at least one must be given.
      def update!(provider, coach, name: KEEP, sports: KEEP, coaches: KEEP, branch_ids: KEEP, details: {})
        attrs = CoachApp::Input.field(:details) { CoachDetails.attributes(details) }
        CoachApp::Input.field(:gender) { CoachApp::Input.invalid! } if attrs.key?(:gender) && attrs[:gender].nil?
        attrs[:name]    = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(name.to_s, max: NAME_MAX) } unless name == KEEP
        sports = CoachApp::Input.field(:sports) { coach_sports(provider, sports) } unless sports == KEEP
        attrs[:coaches] = coaches_flag(coach, coaches) unless coaches == KEEP
        branch_ids = CoachApp::Input.field(:branches) { CoachBranches.parse(branch_ids, provider: provider) } unless branch_ids == KEEP
        CoachApp::Input.invalid! if attrs.empty? && sports == KEEP && branch_ids == KEEP
        # Starting to coach in a one-branch academy needs no choice: that branch, unless the member already has one.
        if attrs[:coaches] == true && branch_ids == KEEP && !coach.coach_branches.exists?
          only = default_branch_ids(provider)
          branch_ids = only if only.any?
        end
        # Whoever coaches at an academy teaches at least one sport.
        if attrs.fetch(:coaches, coach.coaches) && (sports == KEEP ? coach.sport_ids : sports).empty?
          CoachApp::Input.field(:sports) { CoachApp::Input.invalid! }
        end

        save = proc do
          coach.update!(attrs) if attrs.any?
          if sports != KEEP
            save_sports!(provider, coach, sports)
          elsif attrs[:coaches] == true
            # Coaching again with the sports kept from before: one the academy has since dropped is refused.
            SessionSport.within_list!(provider, coach.sport_ids)
          end
          CoachBranches.assign!(coach, branch_ids, provider: provider) unless branch_ids == KEEP
        end
        sports != KEEP || attrs.key?(:coaches) ? SessionSport.changing!(provider, &save) : GymUser.transaction(&save)
        coach
      end

      # Removes an academy coach (RemoveCoachOrchestrator, step 9 of the database plan, 2026-12-22): the same result as before, in a
      # fixed number of queries. 409 for the owner, for booked sessions ahead (with `count`) and for a sport still in use.
      def remove!(provider, coach) = RemoveCoachOrchestrator.call(provider: provider, coach: coach)

      # Upcoming open slots the coach holds that still have a booked or pending-payment client. The removal
      # guard and the admin reassign page both use this, so they agree.
      def booked_upcoming_slots(provider, coach)
        provider.session_slots.where(status: "open", coach_id: coach.id).where("starts_at > ?", Time.current)
                .with_booking("booked", "pending_payment")
      end

      # One phone = one type: a current (not removed) provider member other than +except_user_id+, or a
      # nutrition coach, already has it. A removed member's phone is free again (the unique index ignores
      # removed rows).
      def phone_taken?(e164, except_user_id: nil)
        GymUser.current.where.not(id: except_user_id).exists?(phone: e164) || Coach.exists?(phone: e164)
      end

      private

      # Someone new on a number that was here before starts again, with none of the old files. Returns the stored files, for
      # the caller to delete once the change is saved.
      def start_over!(coach)
        files = SportDocumentFile.where(provider_id: coach.provider_id, gym_user_id: coach.id)
        keys = files.pluck(:file_key)
        files.delete_all
        coach.assign_attributes(approval_status: "waiting", approval_reason: nil, approval_decided_at: nil, approval_decided_by: nil, approval_waiting_since: Time.current)
        keys
      end

      # The WhatsApp invite naming the academy, with the coach app's links (notify invite.coach). Adding the coach again
      # sends it again.
      def invite!(coach)
        Notify.call!(type: "invite.coach", channels: %w[whatsapp], to: { type: "provider", id: coach.id }, refs: { gymUserId: coach.id })
      end

      # A one-branch academy needs no choice; with several, the caller must pick (assign! raises 400).
      def default_branch_ids(provider)
        ids = provider.branches.active.pluck(:id)
        ids.size == 1 ? ids : []
      end

      # A coach's own sports: 1-5 known keys, as ids (an empty list is refused by the callers).
      def coach_sports(_provider, value) = Sports.parse_coach(value)

      # Inside SessionSport.changing! (its lock, approved 2026-12-21, D5). A sport the academy's list lacks is refused
      # (400 "sport not in academy") before anything is saved.
      def save_sports!(provider, coach, sport_ids)
        SessionSport.within_list!(provider, sport_ids)
        coach.sport_ids = sport_ids
      end

      # Only the owner's "I also coach" can be switched; a coach is always a coach.
      def coaches_flag(coach, value)
        CoachApp::Input.invalid! unless coach.is_owner && [ true, false ].include?(value)
        value
      end
    end
  end
end
