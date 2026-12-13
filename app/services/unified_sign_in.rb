# What the unified coach app sign-in answers: a nutrition coach's session or a provider member's.
# Shared by /auth/login and the password reset, so both always give the same body.
module UnifiedSignIn
  def self.for_coach(coach)
    {
      type:         "coach",
      coach:        CoachApp::CoachJson.call(coach),
      accessToken:  CoachApp::AccessToken.sign(coach.id),
      refreshToken: CoachApp::RefreshTokens.issue(coach.id)
    }
  end

  # A coach of an out-of-business academy gets 403 instead of a session.
  def self.for_gym_user(gym_user)
    raise ApiError.new(403, "academy not available") if gym_user.academy_blocked?

    {
      type:         "provider",
      provider:     ProviderApp::ProviderJson.for_member(gym_user.provider, gym_user),
      user:         ProviderApp::GymUserJson.call(gym_user),
      accessToken:  ProviderApp::AccessToken.sign(gym_user.id),
      refreshToken: ProviderApp::RefreshTokens.issue(gym_user.id)
    }
  end
end
