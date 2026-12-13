require "test_helper"

class CoachApp::ProfilesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @coach = Coach.create!(phone: "+201012345690", password_hash: BCrypt::Password.create("current-pass", cost: 4), full_name: "Sara Adel", email: "sara@example.com")
  end

  def patch_profile(body = {}, token: CoachApp::AccessToken.sign(@coach.id), **fields)
    patch "/coach/profile", params: body.merge(fields), as: :json, headers: token ? { "Authorization" => "Bearer #{token}" } : {}
  end

  def returned = response.parsed_body["data"]["coach"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  test "updates every field and returns the camelCase coach" do
    patch_profile(
      fullName: "Sara A.", email: "new@example.com", bio: "Clinical nutritionist",
      specialties: %w[weight_loss womens_health], yearsExperience: 8, currentPassword: "current-pass"
    )

    assert_response :ok
    assert_equal "Sara A.", returned["fullName"]
    assert_equal "new@example.com", returned["email"]
    assert_equal "Clinical nutritionist", returned["bio"]
    assert_equal %w[weight_loss womens_health], returned["specialties"]
    assert_equal 8, returned["yearsExperience"]
    @coach.reload
    assert_equal [ "Sara A.", "new@example.com", "Clinical nutritionist", %w[weight_loss womens_health], 8 ],
      [ @coach.full_name, @coach.email, @coach.bio, @coach.specialties, @coach.years_experience ]
  end

  test "saves gender and date of birth and returns them, null when unset" do
    patch_profile(bio: "Hi")
    assert_nil returned["gender"]
    assert_nil returned["dateOfBirth"]

    patch_profile(gender: "female", dateOfBirth: "1990-03-12")

    assert_response :ok
    assert_equal [ "female", "1990-03-12" ], [ returned["gender"], returned["dateOfBirth"] ]
    @coach.reload
    assert_equal [ "female", Date.new(1990, 3, 12) ], [ @coach.gender, @coach.date_of_birth ]
  end

  test "refuses bad gender and date of birth values" do
    [ { gender: "other" }, { gender: nil }, { dateOfBirth: "1990-02-30" }, { dateOfBirth: "12/03/1990" },
      { dateOfBirth: 1990 }, { dateOfBirth: "1899-12-31" }, { dateOfBirth: 1.day.from_now.to_date.iso8601 },
      { dateOfBirth: 17.years.ago.to_date.iso8601 } ].each do |body|
      patch_profile(body)
      assert_failure 400, "validation failed"
    end
  end

  test "someone turning 18 today may save, turning 18 tomorrow may not" do
    patch_profile(dateOfBirth: 18.years.ago.to_date.iso8601)
    assert_response :ok
    patch_profile(dateOfBirth: (18.years.ago.to_date + 1).iso8601)
    assert_response :bad_request
  end

  test "the response never contains the password hash or commission" do
    patch_profile(bio: "Hi")

    assert_response :ok
    assert_no_match(/password|commission/i, response.body)
  end

  test "a partial update leaves other fields alone" do
    patch_profile(bio: "Hi")

    assert_response :ok
    @coach.reload
    assert_equal [ "Hi", "Sara Adel", "sara@example.com" ], [ @coach.bio, @coach.full_name, @coach.email ]
  end

  test "updated_at changes" do
    before = @coach.reload.updated_at
    travel 1.minute do
      patch_profile(bio: "Hi")
    end

    assert_operator @coach.reload.updated_at, :>, before
  end

  test "Arabic text is kept" do
    patch_profile(bio: "أخصائية تغذية", fullName: "سارة عادل")

    assert_equal "أخصائية تغذية", returned["bio"]
    assert_equal "سارة عادل", returned["fullName"]
  end

  test "bio and fullName are trimmed" do
    patch_profile(bio: "  Hi  ", fullName: "  Sara  ")

    assert_equal [ "Hi", "Sara" ], [ returned["bio"], returned["fullName"] ]
  end

  test "text fields that are blank, too long or not text are refused" do
    [
      { bio: "   " }, { bio: "" }, { bio: nil }, { bio: 5 }, { bio: "a" * 2001 },
      { fullName: "   " }, { fullName: nil }, { fullName: "a" * 101 }
    ].each do |body|
      patch_profile(body)

      assert_failure :bad_request, "validation failed"
    end
    assert_nil @coach.reload.bio
  end

  test "the longest allowed bio and name are accepted" do
    patch_profile(bio: "a" * 2000, fullName: "b" * 100)

    assert_response :ok
  end

  test "yearsExperience must be a whole number from 0 to 80" do
    [ -1, 81, 5.5, "5", nil, true, 2**40 ].each do |years|
      patch_profile(yearsExperience: years)

      assert_failure :bad_request, "validation failed"
    end
    [ 0, 80 ].each do |years|
      patch_profile(yearsExperience: years)

      assert_response :ok
      assert_equal years, returned["yearsExperience"]
    end
  end

  test "an unknown specialty and non-list values are refused" do
    [ %w[weight_loss flying], "weight_loss", 5, nil, [ 5 ], [ { a: 1 } ] ].each do |specialties|
      patch_profile(specialties: specialties)

      assert_failure :bad_request, "validation failed"
    end
    assert_equal [], @coach.reload.specialties
  end

  test "duplicate specialties are removed and an empty list is accepted" do
    patch_profile(specialties: %w[sports sports general])
    assert_equal %w[sports general], returned["specialties"]

    patch_profile(specialties: [])
    assert_response :ok
    assert_equal [], returned["specialties"]
  end

  test "a bad or empty email is refused" do
    [ "not-an-email", "", nil, 5 ].each do |email|
      patch_profile(email: email)

      assert_failure :bad_request, "validation failed"
    end
  end

  test "a taken email is 409, and keeping your own is fine" do
    Coach.create!(phone: "+201012345691", password_hash: "x", full_name: "Other", email: "taken@example.com")

    patch_profile(email: "taken@example.com", currentPassword: "current-pass")
    assert_failure :conflict, "email already registered"

    patch_profile(email: "free@example.com")
    assert_failure :unprocessable_entity, "wrong_password"
    assert_equal "sara@example.com", @coach.reload.email

    patch_profile(email: "sara@example.com")
    assert_response :ok
  end

  test "an empty body is refused" do
    patch_profile({})

    assert_failure :bad_request, "validation failed"
  end

  test "a body with only protected fields is refused and changes nothing" do
    patch_profile(status: "approved", commissionPercent: 1, averageRating: 5, phone: "+201000000000")

    assert_failure :bad_request, "validation failed"
    @coach.reload
    assert_equal [ "incomplete", nil, nil, "+201012345690" ], [ @coach.status, @coach.commission_percent, @coach.average_rating, @coach.phone ]
  end

  test "protected fields beside a real change are ignored" do
    hash = @coach.password_hash
    patch_profile(bio: "Hi", status: "approved", commissionPercent: 1, passwordHash: "stolen", reviewCount: 99)

    assert_response :ok
    @coach.reload
    assert_equal [ "Hi", "incomplete", nil, hash, 0 ], [ @coach.bio, @coach.status, @coach.commission_percent, @coach.password_hash, @coach.review_count ]
  end

  %w[pending_review suspended deactivated rejected].each do |status|
    test "a coach who is #{status} can't edit" do
      @coach.update!(status: status)
      patch_profile(bio: "Hi")

      assert_failure :conflict, "profile not editable in current state"
      assert_nil @coach.reload.bio
    end
  end

  %w[incomplete].each do |status|
    test "a coach who is #{status} can edit" do
      @coach.update!(status: status)
      patch_profile(bio: "Hi")

      assert_response :ok
    end
  end

  test "an approved coach edits the non-identity fields and stays approved" do
    @coach.update!(status: "approved")
    patch_profile(bio: "New bio", specialties: %w[sports], yearsExperience: 7, dateOfBirth: "1990-03-12", gender: "female")

    assert_response :ok
    @coach.reload
    assert_equal [ "approved", "New bio", %w[sports], 7, "1990-03-12", "female" ],
                 [ @coach.status, @coach.bio, @coach.specialties, @coach.years_experience, @coach.date_of_birth.iso8601, @coach.gender ]
    assert_equal "approved", returned["status"]
  end

  test "an approved coach may send the same full name" do
    @coach.update!(status: "approved")
    patch_profile(fullName: " Sara Adel ", bio: "Hi")

    assert_response :ok
    assert_equal [ "Sara Adel", "Hi" ], [ @coach.reload.full_name, @coach.bio ]
  end

  test "an approved coach can't change the full name, and nothing else changes" do
    @coach.update!(status: "approved")
    patch_profile(fullName: "Someone Else", bio: "Hi")

    assert_failure :conflict, "name_change_needs_team"
    @coach.reload
    assert_equal [ "Sara Adel", nil, "approved" ], [ @coach.full_name, @coach.bio, @coach.status ]
  end

  test "an approved coach's email still has to be valid" do
    @coach.update!(status: "approved")
    patch_profile(email: "not-an-email")

    assert_response :bad_request
    assert_equal "sara@example.com", @coach.reload.email
  end

  test "no token is 401" do
    patch_profile({ bio: "Hi" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  test "another coach's profile can't be touched" do
    other = Coach.create!(phone: "+201012345692", password_hash: "x", full_name: "Other")
    patch_profile({ bio: "Mine" }, token: CoachApp::AccessToken.sign(other.id))

    assert_response :ok
    assert_nil @coach.reload.bio
    assert_equal "Mine", other.reload.bio
  end
end
