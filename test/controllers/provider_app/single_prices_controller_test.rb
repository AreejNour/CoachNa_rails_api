require "test_helper"

class ProviderApp::SinglePricesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(status: "approved", owner: true, kind: "academy")
    @provider = Provider.create!(name: "Acad", kind: kind, status: status)
    Branch.create!(provider: @provider, name: "Main", status: "active")
    user = GymUser.create!(provider: @provider, name: "U", phone: "+201099770011", password_hash: HASH,
                           is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(user.id)
  end

  def patch_prices(body, token: @token)
    headers = token ? { "Authorization" => "Bearer #{token}" } : {}
    patch "/provider/single-prices", params: body, headers: headers, as: :json
  end

  test "owner sets both prices" do
    sign_in_as
    patch_prices({ groupPiastres: 15_000, privatePiastres: 40_000 })
    assert_response :ok
    assert_equal({ "groupPiastres" => 15_000, "privatePiastres" => 40_000 },
                 response.parsed_body["data"]["singlePrices"])
    @provider.reload
    assert_equal 15_000, @provider.single_group_price_piastres
    assert_equal 40_000, @provider.single_private_price_piastres
  end

  test "null clears a price and an absent key leaves it alone" do
    sign_in_as
    @provider.update!(single_group_price_piastres: 15_000, single_private_price_piastres: 40_000)
    patch_prices({ groupPiastres: nil })
    assert_response :ok
    assert_equal({ "groupPiastres" => nil, "privatePiastres" => 40_000 }, response.parsed_body["data"]["singlePrices"])
    assert_nil @provider.reload.single_group_price_piastres
  end

  test "a private coach (trainer) owner can set prices" do
    sign_in_as(kind: "trainer")
    patch_prices({ privatePiastres: 30_000 })
    assert_response :ok
  end

  test "an academy coach who is not the owner gets 403" do
    sign_in_as(owner: false)
    patch_prices({ groupPiastres: 15_000 })
    assert_response :forbidden
    assert_nil @provider.reload.single_group_price_piastres
  end

  test "invalid values get 400 and change nothing" do
    sign_in_as
    [ 0, -5, 12.5, "100", true, [ 1 ] ].each do |bad|
      patch_prices({ groupPiastres: bad })
      assert_response :bad_request, "expected 400 for #{bad.inspect}"
    end
    patch_prices({ groupPiastres: 100_000_001 })
    assert_response :bad_request
    patch_prices({ privatePiastres: 99_999_999_999 })
    assert_response :bad_request
    patch_prices({})
    assert_response :bad_request
    assert_nil @provider.reload.single_group_price_piastres
  end

  test "editable in any status, like packages" do
    sign_in_as(status: "pending_review")
    patch_prices({ groupPiastres: 15_000 })
    assert_response :ok
  end

  test "a gym has no single sessions" do
    sign_in_as(kind: "gym")
    patch_prices({ groupPiastres: 15_000 })
    assert_response :forbidden
  end

  test "unauthenticated is rejected" do
    patch_prices({ groupPiastres: 15_000 }, token: nil)
    assert_response :unauthorized
  end

  test "provider json exposes the prices" do
    sign_in_as
    @provider.update!(single_private_price_piastres: 40_000)
    get "/provider/me", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :ok
    assert_equal({ "groupPiastres" => nil, "privatePiastres" => 40_000 },
                 response.parsed_body["data"]["provider"]["singlePrices"])
  end
end
