module ProviderApp
  # Which branches an academy member coaches at. In an academy a NULL coach_id on a rule or slot is nobody yet (A4: the academy
  # will choose); the owner's own rows carry the owner's id.
  module CoachBranches
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

    module_function

    # An Array of ids of this provider's active branches, no duplicates ([] is allowed here).
    def parse(value, provider:)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.all?(String) && value.uniq.size == value.size

      active = provider.branches.active.where(id: value.select { _1.match?(UUID) }).pluck(:id)
      CoachApp::Input.invalid! unless active.size == value.size
      active # normalised (lowercase) ids
    end

    # An academy with one open branch leaves no choice: everyone who coaches and has no open branch works there.
    # Called whenever that can become true: sign-up, a branch added or restored, another one hidden.
    def assign_only!(provider)
      return unless provider.kind == "academy"

      ids = provider.branches.active.pluck(:id)
      return unless ids.one?

      placed = CoachBranch.where(branch_id: ids).select(:gym_user_id)
      provider.gym_users.coaching.where.not(id: placed).find_each { _1.coach_branches.create!(branch_id: ids.first) }
    end

    # Replaces the member's assignments among active branches (hidden-branch ones are kept).
    # keep_busy: never un-assign (and never 409 on) a branch where the member still has slots; used
    # when a removed member is re-added, whose old rules are invisible to the owner.
    def assign!(member, branch_ids, provider:, keep_busy: false)
      active_ids = provider.branches.active.pluck(:id)
      current = member.coach_branches.where(branch_id: active_ids).pluck(:branch_id)
      branch_ids |= current.select { slots_at?(member, _1, provider: provider) } if keep_busy
      CoachApp::Input.invalid! if branch_ids.empty? && member.coaches && active_ids.size >= 2

      removed = current - branch_ids
      removed.each do |branch_id|
        raise ApiError.new(409, "coach has slots at this branch") if slots_at?(member, branch_id, provider: provider)
      end

      member.coach_branches.where(branch_id: removed).delete_all
      (branch_ids - current).each { member.coach_branches.create!(branch_id: _1) }
    end

    def slots_at?(member, branch_id, provider:)
      # A private coach's rows without a coach are their own; an academy's are nobody's (A4).
      owner = member.is_owner && provider.kind != "academy"
      rules = provider.availability_rules.where(branch_id: branch_id)
      slots = provider.session_slots.where(branch_id: branch_id)
                      .where("starts_at > ?", Time.current).where.not(status: "cancelled").standing
      [ rules, slots ].any? do |scope|
        scope.where(coach_id: member.id).or(owner ? scope.where(coach_id: nil) : scope.none).exists?
      end
    end

    # nil means the provider's owner (a null-coach rule/slot).
    def assigned?(member, branch_id, provider:)
      member ||= provider.gym_users.owner.current.first
      return false unless member

      member.coach_branches.exists?(branch_id: branch_id)
    end

    # Active-branch ids per member id, in one query.
    def active_ids_by_member(members)
      CoachBranch.joins(:branch).where(gym_user_id: members.map(&:id), branches: { status: "active" })
                 .pluck(:gym_user_id, :branch_id).group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end
  end
end
