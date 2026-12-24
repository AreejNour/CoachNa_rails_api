module Admin
  # What the provider page says about how each session package sits in the weekly timetable.
  module PackageFitHelper
    # { package id => PackageFit::Result } for the active session packages of a non-gym provider,
    # worked out from one PackageFit.context for all of them. A branch's own package (packages per branch) is checked at
    # that branch only, as the review card does (PackageFit.not_fitting); an academy-wide package has no branch.
    def package_fit_results(provider, packages)
      return {} if provider.kind == "gym"

      sessions = packages.select { _1.session_count && _1.archived_at.nil? }
      return {} if sessions.empty?

      context = ProviderApp::PackageFit.context(provider)
      sessions.to_h do |pk|
        [ pk.id, ProviderApp::PackageFit.call(provider: provider, session_count: pk.session_count,
                                              booking_type: pk.booking_type, duration_days: pk.duration_days,
                                              sport: pk.sport_id, context: context,
                                              branch_id: pk.branch_id) ]
      end
    end

    # Names of the packages that fit at no branch.
    def package_fit_misfits(packages, results)
      packages.select { results[_1.id]&.status == :none }.map(&:name)
    end

    # [{ icon:, text: }] for one package; text is plain, the view escapes it.
    def package_fit_lines(package, fit)
      return [] unless fit

      lines = fit.branches.map do |b|
        if b[:fits]
          { icon: "check", text: "Fits at #{b[:branchName]}" }
        else
          { icon: "alert", text: "#{b[:branchName]}: only #{b[:maxSessions]} fit" }
        end
      end
      lines + fit.no_times_branches.map { { icon: "clock", text: "#{_1[:branchName]}: no #{package.booking_type} times yet" } }
    end

    # A fit is green and a shortfall amber; "no times yet" keeps the list's muted grey.
    def package_fit_color(icon)
      { "check" => ";color:var(--ok)", "alert" => ";color:var(--warn);font-weight:600" }[icon]
    end
  end
end
