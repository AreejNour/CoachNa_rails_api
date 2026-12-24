module ProviderApp
  # When the coach of a session that is being moved isn't free, to grey those times. Moving it is MoveSessionOrchestrator. Also the
  # limits a new time keeps to, which adding a session and "can we move it?" share.
  module SessionReschedule
    MAX_NOTE = 300
    MIN_LEAD = 1.hour
    WINDOW = 30.days
    KEEP = :keep

    Place = Struct.new(:coach, :coach_id, :branch, keyword_init: true)

    # When the coach (the session's own, or another) isn't free, from now to 30 days ahead, by start.
    def self.busy(slot:, coach_id: KEEP)
      provider = slot.provider
      to = place(provider, slot, coach_id, KEEP)
      ProviderApp::CoachCalendar.taken(provider, to.coach_id, except: slot)
                                .where(starts_at: Time.current..(Time.current + WINDOW)).includes(:branch).order(:starts_at, :id).map do |other|
        { startsAt: other.starts_at.iso8601, endsAt: other.ends_at.iso8601, branchName: other.branch.name }
      end
    end

    # The coach and branch asked for. Another coach must coach here and teach the session's sport; any of the
    # provider's active branches will do, also one the coach doesn't usually work at.
    def self.place(provider, slot, coach_id, branch_id)
      owner = provider.gym_users.find_by(is_owner: true)
      # No coach is the owner, except at an academy, where it is nobody yet (A4).
      current = slot.coach_id ? provider.gym_users.find_by(id: slot.coach_id) : (owner unless provider.kind == "academy")
      coach = current
      if coach_id != KEEP && coach_id.to_s != current&.id
        raise ApiError.new(400, "invalid coach") unless provider.kind == "academy"

        coach = ProviderApp::SessionCoachChange.candidate_scope(provider, slot, current).find_by(id: coach_id.to_s.presence) ||
                raise(ApiError.new(400, "invalid coach"))
      end
      branch = slot.branch
      if branch_id != KEEP && branch_id.to_s != slot.branch_id
        branch = provider.branches.active.find_by(id: branch_id.to_s.presence) || raise(ApiError.new(400, "branch not found"))
      end
      Place.new(coach: coach, coach_id: coach&.id == current&.id ? slot.coach_id : (coach.id unless coach.is_owner && provider.kind != "academy"), branch: branch)
    end
    private_class_method :place

    # The provider's other open slots for the slot's coach (NULL coach and the owner are the same person, except at an academy:
    # CoachCalendar).
    def self.coach_slots(slot) = ProviderApp::CoachCalendar.slots(slot.provider, slot.coach_id, except: slot)

    def self.busy_error(clash)
      ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch.name })
    end
  end
end
