require "test_helper"

# PATCH /provider/about: an academy's own description, which clients read first.
class ProviderApp::AboutsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(kind: "academy", status: "approved", owner: true)
    @seq = (@seq || 0) + 1
    @provider = Provider.create!(name: "P#{@seq}", kind: kind, status: status)
    Branch.create!(provider: @provider, name: "Main", status: "active", description: "The branch")
    user = GymUser.create!(provider: @provider, name: "User", phone: "+20109966#{@seq.to_s.rjust(4, '0')}",
                           password_hash: HASH, is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(user.id)
  end

  def save(about)
    patch "/provider/about", params: { about: about }, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  test "an academy owner writes, changes and clears it, while setting up and after approval" do
    %w[incomplete approved].each do |status|
      sign_in_as(status: status)
      save("  Swimming for everyone  ")
      assert_response :ok
      assert_equal "Swimming for everyone", response.parsed_body["data"]["provider"]["about"]
      assert_equal "Swimming for everyone", @provider.reload.about

      save("   ")
      assert_response :ok
      assert_nil @provider.reload.about
    end
  end

  test "it is separate from the branch's description" do
    sign_in_as
    save("The academy")
    assert_equal "The branch", response.parsed_body["data"]["provider"]["description"]
  end

  test "at most 1000 characters" do
    sign_in_as
    save("x" * 1000)
    assert_response :ok
    save("x" * 1001)
    assert_response :bad_request
    assert_equal 1000, @provider.reload.about.length
  end

  test "only an academy has one, and only its owner writes it" do
    %w[trainer gym].each do |kind|
      sign_in_as(kind: kind)
      save("Hello")
      assert_response :forbidden
    end
    sign_in_as(owner: false)
    save("Hello")
    assert_response :forbidden
  end

  test "not while under review" do
    sign_in_as(status: "pending_review")
    save("Hello")
    assert_response :conflict
    assert_nil @provider.reload.about
  end
end
