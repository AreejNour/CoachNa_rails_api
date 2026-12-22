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
    assert_equal %w[swimming], @provider.reload.sport_keys
  end

  test "a private coach cannot set two sports" do
    sign_in_as(kind: "trainer")
    put_sports(%w[swimming padel])
    assert_invalid
  end

  def academy_with_ahmed
    sign_in_as(kind: "academy")
    @provider.sport_ids = Sport.where(key: %w[swimming padel]).ids
    @ahmed = GymUser.create!(provider: @provider, name: "Ahmed", phone: "+201066660003", status: "active", coaches: true)
    @ahmed.sport_ids = [ Sport.find_by!(key: "swimming").id ]
  end

  test "an academy saves its list of sports" do
    sign_in_as(kind: "academy")
    put_sports(%w[padel swimming])

    assert_response :ok
    assert_equal %w[swimming padel], response.parsed_body["data"]["provider"]["sports"]
    assert_equal %w[swimming padel], @provider.reload.sport_keys
  end

  test "an academy keeps at least one sport: an empty list is refused" do
    academy_with_ahmed
    @ahmed.sport_ids = []
    put_sports([])

    assert_invalid
    assert_equal %w[swimming padel], @provider.reload.sport_keys
  end

  test "an academy can't remove a sport a coach teaches: 409 naming the coaches" do
    academy_with_ahmed
    put_sports(%w[padel])

    assert_response :conflict
    assert_equal "sport taught", response.parsed_body["error"]
    assert_equal [ "Ahmed" ], response.parsed_body["coaches"]
    assert_equal %w[swimming padel], @provider.reload.sport_keys
  end

  test "an owner who doesn't coach neither blocks a removal nor is named" do
    academy_with_ahmed
    owner = @provider.gym_users.owner.sole
    owner.update!(coaches: false)
    owner.sport_ids = [ Sport.find_by!(key: "padel").id ]
    put_sports(%w[swimming])

    assert_response :ok
    assert_equal %w[swimming], @provider.reload.sport_keys
  end

  test "an academy removes a sport nobody teaches" do
    academy_with_ahmed
    put_sports(%w[swimming])

    assert_response :ok
    assert_equal %w[swimming], @provider.reload.sport_keys
    assert_equal %w[swimming], @ahmed.sport_keys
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
    assert_equal [], @provider.reload.sport_keys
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
