require "test_helper"
require "support/trips"

class ProviderApp::SessionListInputValidatorTest < ActiveSupport::TestCase
  include Trips

  setup { freeze_time }

  def input(**sent) = assert_no_trips { ProviderApp::SessionListInputValidator.call!(ActionController::Parameters.new(sent)) }

  test "the last 7 days and the days asked for, 14 unless said, kept between 1 and 60" do
    { nil => 14, "" => 14, "30" => 30, "60" => 60, "0" => 1, "-5" => 1, "500" => 60, "x" => 1 }.each do |days, ahead|
      assert_equal 7.days.ago..ahead.days.from_now, input(days: days).window, days.inspect
    end
  end

  test "a range of dates, its end left out, wins over days" do
    from = Time.utc(2026, 12, 1)
    assert_equal from...from + 43.days, input(from: from.iso8601, to: (from + 43.days).iso8601, days: "60").window
  end

  test "a range too long, reversed, empty, half sent or unreadable is refused" do
    [ %w[2026-12-01T00:00:00Z 2027-01-13T00:00:01Z], %w[2026-12-02T00:00:00Z 2026-12-01T00:00:00Z], %w[2026-12-01T00:00:00Z 2026-12-01T00:00:00Z],
      [ "2026-12-01T00:00:00Z", nil ], [ nil, "2026-12-01T00:00:00Z" ], %w[x y] ].each do |from, to|
      error = assert_raises(ApiError, "#{from} #{to}") { input(from: from, to: to) }
      assert_equal 400, error.status
    end
  end

  test "the coach asked for, or none" do
    assert_equal "abc", input(coachId: "abc").coach_id
    assert_nil input(coachId: "").coach_id
    assert_nil input.coach_id
  end
end
