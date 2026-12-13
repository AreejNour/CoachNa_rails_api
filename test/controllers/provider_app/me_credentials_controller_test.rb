require "test_helper"

class ProviderApp::MeCredentialsControllerTest < ActionDispatch::IntegrationTest
  OLD = "old-secret"

  setup do
    @provider = Provider.create!(name: "Acad", kind: "academy", status: "incomplete")
    Branch.create!(provider: @provider, name: "Acad Branch", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099887711", is_owner: true,
                             status: "active", email: "owner@example.com",
                             password_hash: CoachApp::Password.digest(OLD))
    @member = GymUser.create!(provider: @provider, name: "Member", phone: "+201099887712", status: "active",
                              email: "member@example.com", password_hash: CoachApp::Password.digest(OLD))
  end

  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}", "Content-Type" => "application/json" }

  def change_password(user, body) = patch("/provider/me/password", params: body.to_json, headers: auth(user))

  def change_email(user, body) = put("/provider/me/email", params: { currentPassword: OLD }.merge(body).to_json, headers: auth(user))

  def password_is?(user, plain) = CoachApp::Password.verify(plain, user.reload.password_hash)
  def token_live?(token) = ProviderRefreshToken.exists?(token: Digest::SHA256.hexdigest(token))

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  test "both need a token" do
    patch "/provider/me/password", params: { currentPassword: OLD, newPassword: "new-secret" }
    assert_response :unauthorized
    put "/provider/me/email", params: { email: "a@example.com" }
    assert_response :unauthorized
  end

  test "an owner changes the password and gets 204" do
    change_password(@owner, currentPassword: OLD, newPassword: "new-secret")

    assert_response :no_content
    assert password_is?(@owner, "new-secret")
    assert_not password_is?(@owner, OLD)
  end

  test "an academy coach changes the password too" do
    change_password(@member, currentPassword: OLD, newPassword: "new-secret")

    assert_response :no_content
    assert password_is?(@member, "new-secret")
  end

  test "works in every provider status" do
    %w[incomplete pending approved rejected suspended deactivated].each do |status|
      @provider.update!(status: status)
      change_password(@owner, currentPassword: OLD, newPassword: "new-secret")
      assert_response :no_content, status
      @owner.update!(password_hash: CoachApp::Password.digest(OLD))
      change_email(@owner, email: "#{status}@example.com")
      assert_response :ok, status
    end
  end

  test "a wrong current password is 422 wrong_password and changes nothing" do
    change_password(@owner, currentPassword: "nope", newPassword: "new-secret")

    assert_failure 422, "wrong_password"
    assert password_is?(@owner, OLD)
  end

  test "a bad new password is a 400" do
    change_password(@owner, currentPassword: OLD, newPassword: "short")
    assert_failure 400, "validation failed"
    change_password(@owner, currentPassword: OLD, newPassword: "x" * 73)
    assert_failure 400, "password too long"
    change_password(@owner, currentPassword: nil, newPassword: "new-secret")
    assert_failure 400, "validation failed"
  end

  test "other sessions end; the sending device keeps its own with its refresh token" do
    kept = ProviderApp::RefreshTokens.issue(@owner.id)
    other = ProviderApp::RefreshTokens.issue(@owner.id)
    theirs = ProviderApp::RefreshTokens.issue(@member.id)

    change_password(@owner, currentPassword: OLD, newPassword: "new-secret", refreshToken: kept)

    assert token_live?(kept)
    assert_not token_live?(other)
    assert token_live?(theirs)
  end

  test "without a refresh token every session of the user ends" do
    one = ProviderApp::RefreshTokens.issue(@owner.id)

    change_password(@owner, currentPassword: OLD, newPassword: "new-secret")

    assert_not token_live?(one)
  end

  test "someone else's refresh token is not kept" do
    theirs = ProviderApp::RefreshTokens.issue(@member.id)
    mine = ProviderApp::RefreshTokens.issue(@owner.id)

    change_password(@owner, currentPassword: OLD, newPassword: "new-secret", refreshToken: theirs)

    assert_not token_live?(mine)
    assert token_live?(theirs)
  end

  test "an owner changes the email and gets provider and user back" do
    change_email(@owner, email: "  New@Example.COM ")

    assert_response :ok
    data = response.parsed_body["data"]
    assert_equal %w[provider user], data.keys.sort
    assert_equal "new@example.com", data["user"]["email"]
    assert_equal "new@example.com", data["provider"]["email"]
    assert_equal "new@example.com", @owner.reload.email
  end

  test "changing the email needs the current password" do
    [ "wrong-pass", nil ].each do |password|
      change_email(@owner, email: "stolen@example.com", currentPassword: password)
      assert_failure 422, "wrong_password"
    end
    assert_equal "owner@example.com", @owner.reload.email
  end

  test "an academy coach changes the email" do
    change_email(@member, email: "m2@example.com")

    assert_response :ok
    assert_equal "m2@example.com", response.parsed_body["data"]["user"]["email"]
  end

  test "an email already used is 409, in any case, and keeping your own is fine" do
    change_email(@member, email: "OWNER@example.com")
    assert_failure 409, "email already registered"
    assert_equal "member@example.com", @member.reload.email

    change_email(@member, email: "member@example.com")
    assert_response :ok
  end

  test "a bad email is a 400" do
    change_email(@owner, email: "nope")
    assert_failure 400, "validation failed"
    change_email(@owner, {})
    assert_failure 400, "validation failed"
  end

  test "a gym owner can use them too" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    user = GymUser.create!(provider: gym, name: "G", phone: "+201099887713", is_owner: true, status: "active",
                           password_hash: CoachApp::Password.digest(OLD))
    change_password(user, currentPassword: OLD, newPassword: "new-secret")
    assert_response :no_content
  end
end
