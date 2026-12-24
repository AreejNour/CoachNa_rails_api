module Admin
  # What still keeps an approved private coach or academy out of the client app. Mirrors the client
  # listing in coaches_api (src/training/training.service.ts, "Only bookable providers"): an active
  # branch, a weekly slot published on an active branch, an active session package and, at an academy, a coach of one
  # of those slots who takes clients (not rejected, and the academy holds one approved set of the sport's documents: A3). Keep in step.
  # A4: an academy also needs someone who can run its sessions: a coaching member who is neither removed nor rejected (the owner
  # coaching counts), since a time with no coach ("the academy will choose") takes bookings before anyone is put on them.
  module ProviderGoLive
    MESSAGES = { "coach" => "Add a coach who can run sessions, or coach yourself." }.freeze

    def self.missing(provider)
      active_branches = provider.branches.where(status: "active")
      gaps = []
      gaps << "branch" unless active_branches.exists?
      gaps << "package" unless provider.provider_packages.active.where.not(session_count: nil).at_open_branch.exists?
      rules = provider.availability_rules.where(published: true, branch_id: active_branches.select(:id))
      if rules.none? then gaps << "schedule"
      elsif rules.where("coach_takes_clients(provider_id, coach_id, sport_id)").none? || !someone_runs_sessions?(provider) then gaps << "coach"
      end
      gaps
    end

    # A4: any academy member who could be put on a booked session (SessionChangeRules#can_take_it?, without the sport).
    def self.someone_runs_sessions?(provider)
      provider.kind != "academy" || provider.gym_users.where(coaches: true).where.not(status: "removed").where.not(approval_status: "rejected").exists?
    end
  end
end
