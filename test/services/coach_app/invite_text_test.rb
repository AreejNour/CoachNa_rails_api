require "test_helper"

class CoachApp::InviteTextTest < ActiveSupport::TestCase
  LINKS = { "COACH_APP_IOS_URL" => "https://apps.apple.com/x", "COACH_APP_ANDROID_URL" => " https://play.google.com/y " }.freeze

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  test "coach invite names the academy in both languages and ends with both links" do
    body = with_env(LINKS) { CoachApp::InviteText.body(:coach_invite, "Stars Academy") }
    assert_equal 2, body.scan("Stars Academy").size
    assert_includes body, "invited you to coach on Tamareeno"
    assert_includes body, "دعاك للانضمام كمدرب"
    assert body.start_with?("مرحبًا، "), body
    assert_includes body, "iPhone: https://apps.apple.com/x\nAndroid: https://play.google.com/y\n"
    assert body.end_with?("نراك قريبًا! See you soon!"), body
  end

  test "owner invite says the account is ready in both languages and ends with both links" do
    body = with_env(LINKS) { CoachApp::InviteText.body(:owner_ready, "Nile Academy") }
    assert_includes body, "Your Tamareeno account for Nile Academy is ready"
    assert_includes body, "حساب Nile Academy على تمارينو جاهز"
    assert_includes body, "Activate my account"
    assert body.start_with?("مرحبًا، "), body
    assert_includes body, "iPhone: https://apps.apple.com/x\nAndroid: https://play.google.com/y\n"
    assert body.end_with?("نراك قريبًا! See you soon!"), body
  end

  test "an unknown kind raises" do
    assert_raises(ArgumentError) { CoachApp::InviteText.body(:party, "X") }
  end
end
