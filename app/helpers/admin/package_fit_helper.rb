module Admin
  # What the provider page says about how each session package sits in the weekly timetable.
  module PackageFitHelper
    # { package id => [{ icon:, text: }] } for the active session packages of a non-gym provider,
    # worked out from one PackageFit.context for all of them. Text is plain; the view escapes it.
    def package_fit_lines(provider, packages)
      return {} if provider.kind == "gym"

      sessions = packages.select { _1.session_count && _1.archived_at.nil? }
      return {} if sessions.empty?

      context = ProviderApp::PackageFit.context(provider)
      sessions.to_h { [ _1.id, fit_lines_for(provider, _1, context) ] }
    end

    # A fit is green and a shortfall amber; "no times yet" keeps the list's muted grey.
    def package_fit_color(icon)
      { "check" => ";color:var(--ok)", "alert" => ";color:var(--warn);font-weight:600" }[icon]
    end

    private

    def fit_lines_for(provider, package, context)
      fit = ProviderApp::PackageFit.call(provider: provider, session_count: package.session_count,
                                         booking_type: package.booking_type,
                                         duration_days: package.duration_days, context: context)
      lines = fit.branches.map do |b|
        if b[:fits]
          { icon: "check", text: "Fits at #{b[:branchName]}" }
        else
          { icon: "alert", text: "#{b[:branchName]}: only #{b[:maxSessions]} fit" }
        end
      end
      lines + fit.no_times_branches.map { { icon: "clock", text: "#{_1[:branchName]}: no #{package.booking_type} times yet" } }
    end
  end
end
