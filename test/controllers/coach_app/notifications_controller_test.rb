require "test_helper"

class CoachApp::NotificationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @coach = Coach.create!(phone: "+201012340002", password_hash: "h", full_name: "Coach")
    @other = Coach.create!(phone: "+201012340003", password_hash: "h", full_name: "Other")
  end

  def auth = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(@coach.id)}" }
  def data = response.parsed_body["data"]

  def note(coach, at: Time.current, title_en: "English", read_at: nil)
    Notification.create!(recipient_type: "coach", recipient_id: coach.id, type: "coach_status", title: "عربي",
                         title_en: title_en, body: "نص", body_en: "Body", data: {}, created_at: at, read_at: read_at)
  end

  test "GET returns English with lang=en, Arabic otherwise" do
    note(@coach)
    get "/coach/notifications", params: { lang: "en" }, headers: auth
    assert_equal [ "English", "Body" ], data["notifications"].first.values_at("title", "body")
    assert_nil data["nextBefore"]
    get "/coach/notifications", headers: auth
    assert_equal "عربي", data["notifications"].first["title"]
  end

  test "GET falls back to Arabic when there is no English, hides old rows, and pages with before" do
    note(@coach, title_en: nil)
    note(@coach, at: 100.days.ago)
    get "/coach/notifications", params: { lang: "en" }, headers: auth
    assert_equal 1, data["notifications"].size
    assert_equal "عربي", data["notifications"].first["title"]

    Notification.where(recipient_id: @coach.id).delete_all
    55.times { |i| note(@coach, at: (i + 1).minutes.ago) }
    get "/coach/notifications", headers: auth
    assert_equal 50, data["notifications"].size
    cursor = data["nextBefore"]
    assert cursor.present?
    get "/coach/notifications", params: { before: cursor }, headers: auth
    assert_equal 5, data["notifications"].size
    assert_nil data["nextBefore"]
  end

  test "read-all marks only my rows" do
    mine = note(@coach)
    theirs = note(@other)
    post "/coach/notifications/read-all", headers: auth
    assert_response :ok
    assert mine.reload.read_at
    assert_nil theirs.reload.read_at
  end

  test "read marks one of mine, and a coach cannot read another coach's notification" do
    mine = note(@coach)
    theirs = note(@other)
    post "/coach/notifications/#{mine.id}/read", headers: auth
    assert_response :ok
    assert mine.reload.read_at
    post "/coach/notifications/#{theirs.id}/read", headers: auth
    assert_response :not_found
    assert_nil theirs.reload.read_at
  end

  test "unread-count ignores rows older than 90 days" do
    note(@coach)
    note(@coach, at: 100.days.ago)
    get "/coach/notifications/unread-count", headers: auth
    assert_equal 1, data["count"]
  end
end
