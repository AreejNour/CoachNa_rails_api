require "test_helper"

# A4 Task 2: PATCH /provider/schedule-by { scheduleBy } — an academy's owner chooses who the timetable belongs to.
class ProviderApp::ScheduleByControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup { travel_to Time.utc(2030, 12, 1, 10, 0) }
  teardown { travel_back }

  def sign_in_as(owner: true, kind: "academy")
    @provider = give_sports(Provider.create!(name: "Acad", kind: kind, status: "approved"), "swimming")
    @branch = Branch.create!(provider: @provider, name: "Main", status: "active")
    @user = GymUser.create!(provider: @provider, name: "U", phone: "+201099771122", password_hash: HASH,
                            is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(@user.id)
  end

  def patch_setting(body)
    patch "/provider/schedule-by", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  # A weekly time with one session at `at`.
  def weekly_time_with_session(at)
    rule = AvailabilityRule.create!(provider: @provider, branch: @branch, coach_id: @user.id, weekday: at.wday, start_time: "10:00",
                                    end_time: "11:00", kind: "group", capacity: 4, published: true, sport_id: sport_id("swimming"))
    SessionSlot.create!(provider: @provider, branch: @branch, rule: rule, kind: "group", starts_at: at, ends_at: at + 1.hour,
                        capacity: 4, coach_id: @user.id, sport_id: sport_id("swimming"))
    rule
  end

  test "the owner sets each choice when there are no weekly times" do
    sign_in_as
    %w[academy branch coach].each do |choice|
      patch_setting({ scheduleBy: choice })
      assert_response :ok
      assert_equal choice, response.parsed_body["data"]["provider"]["scheduleBy"]
      assert_equal choice, @provider.reload.schedule_by
    end
  end

  test "a future weekly time refuses the change" do
    sign_in_as
    weekly_time_with_session(Time.utc(2030, 12, 8, 8, 0))
    patch_setting({ scheduleBy: "academy" })
    assert_response :conflict
    assert_equal "Remove your weekly times first.", response.parsed_body["error"]
    assert_equal "coach", @provider.reload.schedule_by
  end

  test "weekly times with only past sessions allow it" do
    sign_in_as
    weekly_time_with_session(Time.utc(2030, 11, 24, 8, 0))
    patch_setting({ scheduleBy: "branch" })
    assert_response :ok
    assert_equal "branch", @provider.reload.schedule_by
  end

  test "an academy coach gets 403" do
    sign_in_as(owner: false)
    patch_setting({ scheduleBy: "academy" })
    assert_response :forbidden
    assert_equal "coach", @provider.reload.schedule_by
  end

  test "a private coach gets 409" do
    sign_in_as(kind: "trainer")
    patch_setting({ scheduleBy: "academy" })
    assert_response :conflict
    assert_equal "coach", @provider.reload.schedule_by
  end

  test "anything but the three choices gets 400" do
    sign_in_as
    [ "x", nil, "", 1, [ "academy" ] ].each do |bad|
      patch_setting({ scheduleBy: bad })
      assert_response :bad_request, "expected 400 for #{bad.inspect}"
    end
    assert_equal "coach", @provider.reload.schedule_by
  end

  test "the provider changed since it was read every time gets 409" do
    sign_in_as
    stale = ProviderApp::ScheduleByContext::Loaded.new(id: @provider.id, kind: "academy", version: "0", future_times: false)
    swap_method(ProviderApp::ScheduleByContext, :load, ->(**) { stale }) do
      patch_setting({ scheduleBy: "academy" })
    end
    assert_response :conflict
    assert_equal "coach", @provider.reload.schedule_by
  end

  # A4 review fix 3: the provider row is locked first, then written (the last check for times ahead is in the write).
  test "one read, one lock and one write, however many weekly times" do
    sign_in_as
    [ 1, 6 ].each do |count|
      AvailabilityRule.where(provider: @provider).find_each { |r| SessionSlot.where(rule_id: r.id).delete_all; r.delete }
      count.times { |i| weekly_time_with_session(Time.utc(2030, 11, 3, 8, 0) - i.weeks) }
      sent = []
      counter = ->(*, payload) { sent << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A(BEGIN|COMMIT|SAVEPOINT|RELEASE)/) }
      input = ProviderApp::ScheduleByInputValidator.call!({ scheduleBy: count == 1 ? "academy" : "coach" })
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { ProviderApp::SaveScheduleByOrchestrator.call(provider_id: @provider.id, input: input) }
      assert_equal 3, sent.size, sent.join("\n")
    end
  end
end
