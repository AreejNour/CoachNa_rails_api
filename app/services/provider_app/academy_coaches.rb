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
      # +app_access+ (A2): false adds a coach who never uses the app: active at once, no invite; their notices go to the owner.
      def add!(provider, name:, phone:, sports:, branch_ids: nil, details: {}, app_access: true)
        app_access = app_access_flag(app_access)
        name   = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(name.to_s, max: NAME_MAX) }
        sports = CoachApp::Input.field(:sports) { coach_sports(provider, sports) }
        CoachApp::Input.field(:sports) { CoachApp::Input.invalid! } if sports.empty?
        branch_ids = CoachApp::Input.field(:branches) { CoachBranches.parse(branch_ids, provider: provider) } unless branch_ids.nil?
        details = CoachApp::Input.field(:details) { CoachDetails.attributes(details) }
        # Clients choose by it, so a coach is never added without it.
        CoachApp::Input.field(:gender) { CoachApp::Input.invalid! } if details[:gender].nil?

        # A removed member comes back, and an invited one of the SAME academy is re-invited (update + resend,
        # e.g. the first invite was lost). Any other holder of the phone (active member, another provider, a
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
          coach.update!(name: name, status: app_access ? "invited" : "active", password_hash: nil, coaches: true, is_owner: false,
                        app_access: app_access, **details)
          save_sports!(provider, coach, sports)
          CoachBranches.assign!(coach, branch_ids.presence || default_branch_ids(provider), provider: provider, keep_busy: true)
          # Queued with the add (never for a rolled-back one); the Node worker sends it by WhatsApp (Task 19).
          invite!(coach) if app_access
        end
        old_files.each { Admin::BannerImage.delete(_1) }
        # The invite is queued: it goes out with retries, and a failure shows in the outbox row and the worker's log.
        # Without app access there is no invite to speak of (nil).
        coach.invite_sms_sent = (true if app_access)
        coach
      rescue ActiveRecord::RecordNotUnique
        raise ApiError.new(409, "phone already registered")
      end

      # Every argument defaults to :keep ("not given"); at least one must be given.
      # +app_access+ (A2): off ends the coach's sign-ins and forgets their phones; on again sends the invite to one who never
      # set a password (they become invited), and simply gives access back to one who did.
      def update!(provider, coach, name: KEEP, sports: KEEP, coaches: KEEP, branch_ids: KEEP, details: {}, app_access: KEEP)
        attrs = CoachApp::Input.field(:details) { CoachDetails.attributes(details) }
        CoachApp::Input.field(:gender) { CoachApp::Input.invalid! } if attrs.key?(:gender) && attrs[:gender].nil?
        attrs[:name]    = CoachApp::Input.field(:name) { CoachApp::Input.trimmed(name.to_s, max: NAME_MAX) } unless name == KEEP
        sports = CoachApp::Input.field(:sports) { coach_sports(provider, sports) } unless sports == KEEP
        attrs[:coaches] = coaches_flag(coach, coaches) unless coaches == KEEP
        branch_ids = CoachApp::Input.field(:branches) { CoachBranches.parse(branch_ids, provider: provider) } unless branch_ids == KEEP
        access = access_change(coach, app_access)
        attrs.merge!(access)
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
          access_changed!(coach, access)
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

      def app_access_flag(value)
        CoachApp::Input.field(:appAccess) { CoachApp::Input.invalid! } unless [ true, false ].include?(value)
        value
      end

      # The columns a change of app access sets ({} when it doesn't change). Owners always have access.
      def access_change(coach, value)
        return {} if value == KEEP

        value = app_access_flag(value)
        return {} if value == coach.app_access?

        CoachApp::Input.field(:appAccess) { CoachApp::Input.invalid! } if coach.is_owner
        return { app_access: false } unless value

        # Never signed in: invited again, with the invite. Had a password: access returns as it was.
        coach.password_hash.present? ? { app_access: true } : { app_access: true, status: "invited" }
      end

      # After the coach row is saved: off ends every sign-in and forgets their phones (no push reaches a coach without the
      # app); on for one now invited queues the invite.
      def access_changed!(coach, access)
        return if access.empty?

        if access[:app_access]
          invite!(coach) if access[:status] == "invited"
        else
          RefreshTokens.revoke_all(coach.id)
          DeviceToken.where(owner_type: "provider", owner_id: coach.id).delete_all
        end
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
