require "support/weekly_times"

# The save as it was before the layers, and a way to compare the two on the same start: each saves, a picture is taken of
# every row, and it is undone. Goes when the old services do.
module WeeklyTimesOldRoute
  include WeeklyTimes

  IGNORED = %w[id created_at updated_at].freeze

  def old_route(params, user)
    provider = Provider.find(@provider.id)
    raise ApiError.new(409, "schedule not editable in current state") unless provider.week_editable?

    input = ProviderApp::SessionsSave.parse(params, provider: provider)
    [ input[:branch], *input[:groups].flat_map { _1[:existing].map(&:branch) } ].uniq.each { old_allow!(user, "schedule.manage", _1) }
    if input[:week]
      old_allow!(user, "branch.edit", input[:branch]) if input[:branch].session_minutes != input[:week][:session_minutes]
      ProviderApp::ScheduleRules.require_assigned!(provider, input[:coach_id], input[:branch].id)
    end
    result = ProviderApp::SessionsSave.call(provider: provider, input: input)
    { rules: result[:rules].map { ProviderApp::AvailabilityRuleJson.call(_1) }, keptBooked: result[:kept_booked], closedPrivate: result[:closed_private], bookedPrivate: result[:booked_private] }
  end

  def old_allow!(user, key, branch)
    raise ApiError.new(403, "forbidden") unless ProviderApp::Permissions.allows?(user, key, branch_id: branch.id)
  end

  def new_route(params, user)
    input = ProviderApp::WeeklyTimesInputValidator.call!(params)
    ProviderApp::WeeklyTimesResponseDto.new(ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: user, input: input)).as_json
  end

  # [the answer or the refusal, every row afterwards]
  def outcome
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      answer = begin
        yield.tap { |json| json[:rules] = json[:rules].map { _1.except(:id) }.sort_by(&:to_s) } # two at one hour come in any order
      rescue ApiError => e
        [ e.status, e.message ]
      end
      result = [ answer, (picture if answer.is_a?(Hash)) ]
      raise ActiveRecord::Rollback
    end
    result
  end

  # New rows have new ids: a weekly time is known by what it is, and a session's `rule_id` by that.
  def picture
    times = AvailabilityRule.where(provider_id: @provider.id).to_a
    names = times.to_h { [ _1.id, _1.attributes.values_at("kind", "weekday", "start_time", "end_time", "branch_id", "coach_id").to_s ] }
    sessions = SessionSlot.where(provider_id: @provider.id).to_a
    booked = Booking.where(provider_id: @provider.id).pluck(:slot_id).to_set
    { times: times.map { _1.attributes.except(*IGNORED).to_s }.sort,
      sessions: sessions.map { [ _1.attributes.except(*IGNORED, "rule_id"), names.fetch(_1.rule_id, _1.rule_id), (_1.id if booked.include?(_1.id)) ].to_s }.sort,
      branches: Branch.where(provider_id: @provider.id).order(:id).pluck(:id, :session_minutes) }
  end

  # `any_refusal`: when several things are wrong, the two may name another one first.
  def assert_same_save(label = nil, user: @owner, any_refusal: false, **sent)
    old, new = [ outcome { old_route(params(**sent), user) }, outcome { new_route(params(**sent), user) } ]
    return old[0] if any_refusal && old[0].is_a?(Array) && new[0].is_a?(Array)

    assert_equal old[0], new[0], "#{label}: the answer. Sent: #{sent.to_json}"
    old[1]&.each_key { |rows| assert_equal [ [], [] ], [ old[1][rows] - new[1][rows], new[1][rows] - old[1][rows] ], "#{label}: #{rows}, only old | only new. Sent: #{sent.to_json}" }
    assert old[1] == new[1], "#{label}: the number of same rows"
    old[0]
  end
end
