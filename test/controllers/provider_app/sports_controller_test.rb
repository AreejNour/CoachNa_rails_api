require "test_helper"

class ProviderApp::SportsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(kind:, status: "incomplete")
    @seq = (@seq || 0) + 1
    @provider = Provider.create!(name: "P#{@seq}", kind: kind, status: status)
    Branch.create!(provider: @provider, name: "Main", status: "active")
    owner = GymUser.create!(provider: @provider, name: "Owner", phone: "+20109977#{@seq.to_s.rjust(4, '0')}",
                            password_hash: HASH, is_owner: true, status: "active")
    @token = ProviderApp::AccessToken.sign(owner.id)
  end

  def put_sports(sports)
    patch "/provider/sports", params: { sports: sports }, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  def assert_invalid
    assert_response :bad_request
    assert_equal "validation failed", response.parsed_body["error"]
  end

  test "a private coach sets exactly one sport" do
    sign_in_as(kind: "trainer")
    put_sports(%w[swimming])

    assert_response :ok
    assert_equal %w[swimming], response.parsed_body["data"]["provider"]["sports"]
    assert_equal %w[swimming], @provider.reload.sports
  end

  test "a private coach cannot set two sports" do
    sign_in_as(kind: "trainer")
    put_sports(%w[swimming padel])
    assert_invalid
  end

  test "an academy sets exactly one sport" do
    sign_in_as(kind: "academy")
    put_sports(%w[swimming])
    assert_response :ok
    assert_equal %w[swimming], @provider.reload.sports

    put_sports(%w[swimming tennis])
    assert_invalid
  end

  test "an academy can clear its sport to go per coach, which copies it onto every coach" do
    sign_in_as(kind: "academy")
    @provider.update!(sports: %w[swimming])
    coach = GymUser.create!(provider: @provider, name: "Sara", phone: "+201066660001", status: "invited")
    gone = GymUser.create!(provider: @provider, name: "Gone", phone: "+201066660002", status: "removed")

    put_sports([])

    assert_response :ok
    assert_equal [], @provider.reload.sports
    assert_equal %w[swimming], coach.reload.sports
    assert_equal [], gone.reload.sports
  end

  test "setting an academy sport clears every coach's own sports" do
    sign_in_as(kind: "academy")
    coach = GymUser.create!(provider: @provider, name: "Sara", phone: "+201066660003", status: "invited", sports: %w[tennis])

    put_sports(%w[swimming])

    assert_response :ok
    assert_equal [], coach.reload.sports
  end

  test "a private coach still needs at least one sport" do
    sign_in_as(kind: "trainer")
    put_sports([])
    assert_invalid
  end

  test "junk sports are refused" do
    sign_in_as(kind: "trainer")
    [ %w[chess], %w[football football], "football", %w[football swimming tennis padel basketball yoga], [] ].each do |value|
      put_sports(value)
      assert_invalid
    end
    assert_equal [], @provider.reload.sports
  end

  test "a gym cannot set sports" do
    sign_in_as(kind: "gym")
    put_sports(%w[fitness])
    assert_invalid
  end

  test "an approved provider can still change sports and stays approved" do
    sign_in_as(kind: "trainer", status: "approved")
    put_sports(%w[tennis])

    assert_response :ok
    assert_equal "approved", @provider.reload.status
  end

  test "a provider under review cannot change sports" do
    sign_in_as(kind: "trainer", status: "pending_review")
    put_sports(%w[tennis])

    assert_response :conflict
    assert_equal "sports not editable", response.parsed_body["error"]
  end

  test "without token returns 401" do
    patch "/provider/sports", params: { sports: %w[tennis] }, as: :json
    assert_response :unauthorized
  end
end
