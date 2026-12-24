module ProviderApp
  # Who could take an academy's session from its coach (same time, branch and clients), for the lists to choose from. Giving it
  # away is GiveSessionOrchestrator. The coach can be from any branch, must teach the session's sport and be free then
  # (CoachCalendar). The owner is a candidate too, with their own gym user id (A4: at an academy no coach means "the academy will
  # choose", so the owner's sessions carry the owner's id).
  module SessionCoachChange
    MAX_NOTE = 300

    def self.coaches(provider) = provider.gym_users.coaching

    # Everyone who coaches here, at any branch, and teaches the slot's sport, minus the current coach. For a booked
    # session, only approved ones.
    def self.candidate_scope(provider, slot, old)
      scope = coaches(provider)
      # The coach's own sports (sports table design, rule 1), never the academy's list.
      scope = scope.where(id: CoachSport.where(sport_id: slot.sport_id).select(:gym_user_id)) if slot.sport_id
      # Somebody is booked: only a coach clients could have chosen themselves.
      if slot.bookings.where(status: %w[booked pending_payment]).exists?
        scope = scope.where("coach_takes_clients(gym_users.provider_id, gym_users.id, CAST(? AS uuid))", slot.sport_id)
      end
      old ? scope.where.not(id: old.id) : scope
    end

    # [{ id:, name:, free:, busy:, branchName: }] those of the session's branch first (A4), then the others; free before busy
    # in each, then by name.
    # `branchName` is set for a coach who doesn't work at the session's branch: where they do (or "").
    def self.candidates(provider:, slot:)
      old = SessionCoachPush.coach_of(slot, provider)
      members = candidate_scope(provider, slot, old).to_a
      at = CoachBranches.active_ids_by_member(members)
      names = provider.branches.pluck(:id, :name).to_h
      list = members.map do |member|
        clash = CoachCalendar.clash(provider, member.id, slot.starts_at, slot.ends_at, except: slot)
        own = at[member.id] || []
        { id: member.id, name: member.name, free: clash.nil?,
          branchName: (names[own.first].to_s unless own.include?(slot.branch_id)),
          busy: clash && { startsAt: clash.starts_at.iso8601, branchName: clash.branch.name } }
      end
      list.sort_by { [ list_rank(_1), _1[:name].to_s.downcase, _1[:id] ] }
    end

    def self.list_rank(item) = [ item[:branchName].nil? ? 0 : 1, item[:free] ? 0 : 1 ]
  end
end
