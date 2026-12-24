module ProviderApp
  # Whether a session package can ever be used up in the weekly timetable: for each active branch
  # with published times of the package's type, the most sessions that fit in the package's duration
  # (capped at the 8 weeks for which sessions are generated). Branches with no times of the type
  # are listed apart and never change the status. Status is :ok (fits everywhere), :partial,
  # :none (fits at no branch) or :no_times (no published times of the type at all).
  module PackageFit
    HORIZON_DAYS = SlotGenerator::WEEKS_AHEAD_DEFAULT * 7

    Result = Struct.new(:status, :branches, :no_times_branches)

    # The largest number of days in the first min(duration_days, HORIZON_DAYS) days, counting from a
    # start day in weekdays, whose weekday is in weekdays. Weekdays are 0 = Sunday.
    def self.max_sessions(weekdays, duration_days)
      days = weekdays.uniq
      return 0 if days.empty?

      span = [ duration_days, HORIZON_DAYS ].min
      days.map { |start| (0...span).count { |i| days.include?((start + i) % 7) } }.max
    end

    # What a fit check reads from the database, loaded once per provider (two queries) and shared by
    # every package checked: active branches as [id, name] by name, and published rules at them as
    # [branch_id, kinds, weekday, audiences, sport_id]. C: an open time allows several kinds and audiences (coaches_api
    # package-fit.ts).
    Context = Struct.new(:branches, :rules)

    def self.context(provider)
      active = provider.branches.active
      rules = provider.availability_rules.where(published: true, branch_id: active.select(:id)).pluck(:branch_id, :kinds, :weekday, :audiences, :sport_id)
      Context.new(active.order(:name, :id).pluck(:id, :name), rules.map { |id, kinds, day, audiences, sport| [ id, Array(kinds), day, Array(audiences), sport ] })
    end

    # Who can attend a class of each audience: a client belongs to one of these groups, so the sessions
    # she can use are those of one group, never a mix of women's and kids' classes.
    CLIENT_GROUPS = [ %w[women mixed], %w[men mixed], %w[kids] ].freeze

    # The most sessions one client can attend, as the best of the client groups. rows are
    # [weekday, audiences] of one branch's rules of the package's type (C: an open time counts for every group one of its
    # audiences is for).
    def self.best_for_a_client(rows, duration_days)
      CLIENT_GROUPS.map do |audiences|
        max_sessions(rows.select { |_, theirs| theirs.intersect?(audiences) }.map(&:first), duration_days)
      end.max
    end
    private_class_method :best_for_a_client

    # `sport`: the package's sport id; only weekly times of that sport count. `branch_id`: a branch's own package (packages
    # per branch) is checked at that branch only.
    def self.call(provider:, session_count:, booking_type:, duration_days:, sport: nil, context: nil, branch_id: nil)
      context ||= context(provider)
      weekdays = Hash.new { |h, k| h[k] = [] }
      context.rules.each do |rule_branch, kinds, weekday, audiences, rule_sport|
        weekdays[rule_branch] << [ weekday, audiences ] if kinds.include?(booking_type) && SessionSport.same?(rule_sport, sport)
      end

      branches = []
      no_times = []
      context.branches.each do |id, name|
        next if branch_id && id != branch_id

        days = weekdays.fetch(id, nil)
        if days.nil?
          no_times << { branchId: id, branchName: name }
        else
          max = best_for_a_client(days, duration_days)
          branches << { branchId: id, branchName: name, maxSessions: max,
                        maxSessionsLongest: best_for_a_client(days, HORIZON_DAYS), fits: max >= session_count }
        end
      end

      Result.new(status(branches), branches, no_times)
    end

    # The fit check of a package about to be saved. attrs are PackageParams' output. Gyms and edits
    # that leave session_count, duration_days, booking_type and sport_id unchanged are not checked (nil).
    # Raises a 422 carrying the branches when the package fits at none of them.
    def self.check!(provider:, attrs:, package: nil)
      return nil if provider.kind == "gym"
      return nil if package && !sport_chosen?(provider, package, attrs) &&
                    %i[session_count duration_days booking_type branch_id].all? { package[_1] == attrs[_1] }

      result = call(provider: provider, session_count: attrs[:session_count],
                    booking_type: attrs[:booking_type], duration_days: attrs[:duration_days], sport: attrs[:sport_id],
                    branch_id: attrs[:branch_id])
      raise ApiError.new(422, "package does not fit", fit: result.branches) if result.status == :none

      result
    end

    # Someone chose another sport; an empty one filled in with the only sport taught here is no change.
    def self.sport_chosen?(provider, package, attrs)
      package.sport_id != attrs[:sport_id] && (package.sport_id.present? || SessionSport.package_choices(provider).many?)
    end
    private_class_method :sport_chosen?

    # True when a non-gym provider has an active session package that fits at no branch.
    def self.any_none?(provider) = not_fitting(provider).any?

    # Those packages, oldest first.
    def self.not_fitting(provider)
      return [] if provider.kind == "gym"

      packages = provider.provider_packages.active.where.not(session_count: nil).order(:created_at, :id).to_a
      return [] if packages.empty?

      context = context(provider)
      packages.select do |pk|
        call(provider: provider, session_count: pk.session_count, booking_type: pk.booking_type,
             duration_days: pk.duration_days, sport: pk.sport_id, context: context,
             branch_id: pk.branch_id).status == :none
      end
    end

    def self.status(branches)
      return :no_times if branches.empty?

      fits = branches.count { _1[:fits] }
      return :none if fits.zero?

      fits == branches.size ? :ok : :partial
    end
    private_class_method :status
  end
end
