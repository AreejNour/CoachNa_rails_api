require "test_helper"

class CoachApp::PasswordChangeControllerTest < ActionDispatch::IntegrationTest
  setup do
    @coach = Coach.create!(phone: "+201012348201", password_hash: CoachApp::Password.digest("old-secret"),
                           full_name: "Karim")
  end

  def auth = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(@coach.id)}" }

  def change(body)
    patch "/coach/me/password", params: body.to_json, headers: auth.merge("Content-Type" => "application/json")
  end

  def password_is?(plain) = CoachApp::Password.verify(plain, @coach.reload.password_hash)
  def token_live?(token) = CoachRefreshToken.exists?(token: Digest::SHA256.hexdigest(token))

  test "needs a token" do
    patch "/coach/me/password", params: { currentPassword: "old-secret", newPassword: "new-secret" }
    assert_response :unauthorized
  end

  test "changes the password and answers 204" do
    change(currentPassword: "old-secret", newPassword: "new-secret")

    assert_response :no_content
    assert password_is?("new-secret")
    assert_not password_is?("old-secret")
  end

  test "a wrong current password is a 422 wrong_password and changes nothing" do
    phone = CoachApp::RefreshTokens.issue(@coach.id)

    change(currentPassword: "not-it", newPassword: "new-secret")

    assert_response :unprocessable_entity
    assert_equal({ "success" => false, "error" => "wrong_password" }, response.parsed_body)
    assert password_is?("old-secret")
    assert token_live?(phone)
  end

  test "success signs the coach out of their other devices but keeps the one that asked" do
    this_device = CoachApp::RefreshTokens.issue(@coach.id)
    other_device = CoachApp::RefreshTokens.issue(@coach.id)
    other_coach = Coach.create!(phone: "+201012348202", password_hash: "h", full_name: "Other")
    theirs = CoachApp::RefreshTokens.issue(other_coach.id)

    change(currentPassword: "old-secret", newPassword: "new-secret", refreshToken: this_device)

    assert_response :no_content
    assert token_live?(this_device)
    assert_not token_live?(other_device)
    assert token_live?(theirs)
  end

  test "without the asking device's refresh token every session ends" do
    token = CoachApp::RefreshTokens.issue(@coach.id)

    change(currentPassword: "old-secret", newPassword: "new-secret")

    assert_response :no_content
    assert_not token_live?(token)
  end

  test "a new password under 8 characters or a missing field is a 400, changing nothing" do
    [ { currentPassword: "old-secret", newPassword: "short" },
      { currentPassword: "old-secret" },
      { newPassword: "new-secret" },
      { currentPassword: "old-secret", newPassword: "bad\u0000password" } ].each do |body|
      change(body)

      assert_response :bad_request
      assert_equal({ "success" => false, "error" => "validation failed" }, response.parsed_body)
    end
    assert password_is?("old-secret")
  end
end
