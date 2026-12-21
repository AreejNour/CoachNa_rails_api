require "test_helper"

class ProviderApp::MeControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
    # password_hash is NOT NULL; use the same bcrypt placeholder from sessions_controller_test
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887766",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
  end

  def get_me(token: nil)
    headers = token ? { "Authorization" => "Bearer #{token}" } : {}
    get "/provider/me", headers: headers, as: :json
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def data = response.parsed_body["data"]

  # --- no / invalid token

  test "no Authorization header returns 401 unauthorized" do
    get_me

    assert_failure :unauthorized, "unauthorized"
  end

  test "invalid token returns 401 unauthorized" do
    get_me(token: "not-a-valid-jwt")

    assert_failure :unauthorized, "unauthorized"
  end

  # --- valid token

  test "valid provider token returns 200 with provider and user" do
    token = ProviderApp::AccessToken.sign(@gym_user.id)
    get_me(token: token)

    assert_response :ok
    assert_equal %w[provider user], data.keys.sort
    assert_equal @provider.id, data["provider"]["id"]
    assert_equal @gym_user.id, data["user"]["id"]
    assert_equal [], data["provider"]["sports"]
  end

  test "data.user.isOwner is true for the owner" do
    token = ProviderApp::AccessToken.sign(@gym_user.id)
    get_me(token: token)

    assert_response :ok
    assert_equal true, data["user"]["isOwner"]
  end

  test "data.provider contains kind and name" do
    token = ProviderApp::AccessToken.sign(@gym_user.id)
    get_me(token: token)

    assert_response :ok
    assert_equal "trainer",        data["provider"]["kind"]
    assert_equal "Test Trainer",   data["provider"]["name"]
  end

  test "data.provider includes audience for the owner" do
    token = ProviderApp::AccessToken.sign(@gym_user.id)
    get_me(token: token)

    assert_response :ok
    assert_equal "mixed", data["provider"]["audience"]
  end

  test "data.provider includes audience for an academy coach (non-owner)" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete", audience: "kids")
    Branch.create!(provider: academy, name: "Acad Branch", status: "active")
    coach = GymUser.create!(
      provider: academy, name: "Coach", phone: "+201099887700",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: false, status: "active"
    )
    get_me(token: ProviderApp::AccessToken.sign(coach.id))

    assert_response :ok
    assert_equal "kids", data["provider"]["audience"]
  end

  test "data.provider includes peopleOfDetermination for the owner" do
    get_me(token: ProviderApp::AccessToken.sign(@gym_user.id))
    assert_equal false, data["provider"]["peopleOfDetermination"]
  end

  test "data.provider includes peopleOfDetermination for an academy coach" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete", people_of_determination: true)
    Branch.create!(provider: academy, name: "Acad Branch", status: "active")
    coach = GymUser.create!(
      provider: academy, name: "Coach", phone: "+201099887701",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: false, status: "active"
    )
    get_me(token: ProviderApp::AccessToken.sign(coach.id))
    assert_equal true, data["provider"]["peopleOfDetermination"]
  end
  # Sports step 1: the shipped coach app offers the place's sports whenever that list is non-empty, so an academy
  # still gets [] (its coaches pick from every sport) until step 3. Temporary, see docs/temporary-code-to-remove.md.
  test "an academy owner gets no sports even with the academy's own list" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete")
    Branch.create!(provider: academy, name: "Acad Branch", status: "active")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201099887702", is_owner: true, status: "active",
                            password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S")
    give_sports(academy, :swimming, :padel)
    get_me(token: ProviderApp::AccessToken.sign(owner.id))

    assert_response :ok
    assert_equal [], data["provider"]["sports"]
  end

  test "an academy coach gets no sports for the academy even with its own list" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete")
    Branch.create!(provider: academy, name: "Acad Branch", status: "active")
    coach = GymUser.create!(provider: academy, name: "Coach", phone: "+201099887703", status: "active",
                            password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S")
    give_sports(academy, :swimming, :padel)
    get_me(token: ProviderApp::AccessToken.sign(coach.id))

    assert_response :ok
    assert_equal [], data["provider"]["sports"]
  end

  test "a private coach still gets their sport" do
    give_sports(@provider, :tennis)
    get_me(token: ProviderApp::AccessToken.sign(@gym_user.id))

    assert_response :ok
    assert_equal %w[tennis], data["provider"]["sports"]
  end
end
