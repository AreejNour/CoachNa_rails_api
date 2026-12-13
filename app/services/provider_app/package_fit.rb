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

    # Published rules at active branches as [branch_id, kind, weekday], in one query.
    def self.rules_for(provider)
      provider.availability_rules.where(published: true, branch_id: provider.branches.active.select(:id))
              .pluck(:branch_id, :kind, :weekday)
    end

    def self.call(provider:, session_count:, booking_type:, duration_days:, rules: nil)
      weekdays = Hash.new { |h, k| h[k] = [] }
      (rules || rules_for(provider)).each do |branch_id, kind, weekday|
        weekdays[branch_id] << weekday if kind == booking_type
      end

      branches = []
      no_times = []
      provider.branches.active.order(:name, :id).each do |branch|
        days = weekdays.fetch(branch.id, nil)
        if days.nil?
          no_times << { branchId: branch.id, branchName: branch.name }
        else
          max = max_sessions(days, duration_days)
          branches << { branchId: branch.id, branchName: branch.name, maxSessions: max, fits: max >= session_count }
        end
      end

      Result.new(status(branches), branches, no_times)
    end

    # The fit check of a package about to be saved. attrs are PackageParams' output. Gyms and edits
    # that leave session_count, duration_days and booking_type unchanged are not checked (nil).
    # Raises a 422 carrying the branches when the package fits at none of them.
    def self.check!(provider:, attrs:, package: nil)
      return nil if provider.kind == "gym"
      return nil if package && %i[session_count duration_days booking_type].all? { package[_1] == attrs[_1] }

      result = call(provider: provider, session_count: attrs[:session_count],
                    booking_type: attrs[:booking_type], duration_days: attrs[:duration_days])
      raise ApiError.new(422, "package does not fit", fit: result.branches) if result.status == :none

      result
    end

    # True when a non-gym provider has an active session package that fits at no branch.
    def self.any_none?(provider)
      return false if provider.kind == "gym"

      packages = provider.provider_packages.active.where.not(session_count: nil).to_a
      return false if packages.empty?

      rules = rules_for(provider)
      packages.any? do |pk|
        call(provider: provider, session_count: pk.session_count, booking_type: pk.booking_type,
             duration_days: pk.duration_days, rules: rules).status == :none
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
