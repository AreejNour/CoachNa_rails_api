module ProviderApp
  # An academy's or private coach's cancellation rules: for all its branches and coaches. Every booking keeps a
  # copy of the rules it was made under (the Node API's src/training/cancel-rules.ts applies them), so a change
  # is for new bookings only.
  #  - freeHours: until this long before the start, cancelling or switching costs nothing
  #  - lateSwitch: after that, switching is allowed once (until an hour before), or not at all
  #  - lateReturns: after that, a cancelled session goes back to the client, or counts as used
  module CancelRules
    # 24 is the most: "can't make it" opens 48 hours before, so there is always a free day after it.
    FREE_HOURS = [ 6, 12, 24 ].freeze
    COLUMNS = { freeHours: :cancel_free_hours, lateSwitch: :late_switch, lateReturns: :late_cancel_returns }.freeze

    module_function

    def json(provider) = COLUMNS.transform_values { provider[_1] }

    # All three, as the screen sends them.
    def parse(params)
      CoachApp::Input.invalid!(:free_hours) unless FREE_HOURS.include?(params[:freeHours])
      %i[lateSwitch lateReturns].each { CoachApp::Input.invalid!(_1) unless [ true, false ].include?(params[_1]) }
      COLUMNS.to_h { |key, column| [ column, params[key] ] }
    end

    # The copy for a booking being made, or for one that takes another's place (`from` a booking).
    def copy(from) = COLUMNS.values.index_with { from[_1] }
  end
end
