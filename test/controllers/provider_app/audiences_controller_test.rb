require "test_helper"

class ProviderApp::AudiencesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(status: "approved", owner: true, kind: "academy")
    @provider = Provider.create!(name: "Acad", kind: kind, status: status)
    Branch.create!(provider: @provider, name: "Main", status: "active")
    user = GymUser.create!(provider: @provider, name: "U", phone: "+201099770001", password_hash: HASH,
                           is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(user.id)
  end

  def patch_audience(value, token: @token)
    headers = token ? { "Authorization" => "Bearer #{token}" } : {}
    patch "/provider/audience", params: { audience: value }, headers: headers, as: :json
  end

  test "owner of an approved academy sets the audience" do
    sign_in_as
    patch_audience("women")
    assert_response :ok
    assert_equal "women", response.parsed_body["data"]["provider"]["audience"]
    assert_equal "women", @provider.reload.audience
  end

  test "unknown audience is rejected" do
    sign_in_as
    patch_audience("teens")
    assert_response :bad_request
    assert_equal "validation failed", response.parsed_body["error"]
  end

  test "not editable while pending review" do
    sign_in_as(status: "pending_review")
    patch_audience("women")
    assert_response :conflict
    assert_equal "audience not editable", response.parsed_body["error"]
  end

  test "an academy coach cannot edit" do
    sign_in_as(owner: false)
    patch_audience("women")
    assert_response :forbidden
  end

  test "unauthenticated is rejected" do
    patch_audience("women", token: nil)
    assert_response :unauthorized
  end

  test "a gym cannot set the audience" do
    sign_in_as(kind: "gym")
    patch_audience("women")
    assert_response :forbidden
    assert_equal "audience not available", response.parsed_body["error"]
    assert_equal "mixed", @provider.reload.audience
  end

  def patch_body(body)
    patch "/provider/audience", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  test "children's ages are saved, shown and cleared, leaving the rest alone" do
    sign_in_as
    @provider.update!(audience: "women", people_of_determination: true)
    patch_body({ childAges: { min: 5, max: 14 } })
    assert_response :ok
    assert_equal({ "min" => 5, "max" => 14 }, response.parsed_body["data"]["provider"]["childAges"])
    assert_equal [ "women", true ], @provider.reload.then { [ _1.audience, _1.people_of_determination ] }
    patch_body({ audience: "women" })
    assert_equal [ 5, 14 ], @provider.reload.then { [ _1.child_min_age, _1.child_max_age ] }
    patch_body({ childAges: nil })
    assert_nil response.parsed_body["data"]["provider"]["childAges"]
    assert_nil @provider.reload.child_ages
  end

  test "children's ages that are not a range from 1 to 17 are rejected" do
    sign_in_as
    [ 5, {}, { min: 5 }, { min: 0, max: 5 }, { min: 5, max: 18 }, { min: 9, max: 8 }, { min: "5", max: "9" } ].each do |ages|
      patch_body({ childAges: ages })
      assert_response :bad_request, ages.inspect
    end
    assert_nil @provider.reload.child_ages
  end

  test "tag only saves the tag and leaves audience and sessions alone" do
    sign_in_as
    @provider.update!(audience: "women")
    patch_body({ peopleOfDetermination: true })
    assert_response :ok
    assert_equal true, response.parsed_body["data"]["provider"]["peopleOfDetermination"]
    assert_equal true, @provider.reload.people_of_determination
    assert_equal "women", @provider.audience
  end

  test "audience only leaves the tag unchanged" do
    sign_in_as
    @provider.update!(people_of_determination: true)
    patch_body({ audience: "men" })
    assert_response :ok
    assert_equal "men", @provider.reload.audience
    assert_equal true, @provider.people_of_determination
  end

  test "both keys save both" do
    sign_in_as
    patch_body({ audience: "kids", peopleOfDetermination: true })
    assert_response :ok
    assert_equal "kids", @provider.reload.audience
    assert_equal true, @provider.people_of_determination
  end

  test "tag can be switched off" do
    sign_in_as
    @provider.update!(people_of_determination: true)
    patch_body({ peopleOfDetermination: false })
    assert_response :ok
    assert_equal false, @provider.reload.people_of_determination
  end

  test "string tag is rejected without coercion" do
    sign_in_as
    patch_body({ peopleOfDetermination: "true" })
    assert_response :bad_request
    assert_equal false, @provider.reload.people_of_determination
  end

  test "empty body is rejected" do
    sign_in_as
    patch_body({})
    assert_response :bad_request
  end

  test "invalid audience with a valid tag writes nothing" do
    sign_in_as
    patch_body({ audience: "teens", peopleOfDetermination: true })
    assert_response :bad_request
    assert_equal false, @provider.reload.people_of_determination
  end
  test "owner sets several audiences" do
    sign_in_as
    patch_body({ audiences: %w[kids women] })
    assert_response :ok
    body = response.parsed_body["data"]["provider"]
    assert_equal %w[women kids], body["audiences"]
    assert_equal "mixed", body["audience"]
    assert_equal %w[women kids], @provider.reload.audiences
  end

  test "an empty, repeated or unknown audiences list is rejected" do
    sign_in_as
    [ [], %w[women women], %w[women teens], "women", [ 1 ] ].each do |list|
      patch_body({ audiences: list })
      assert_response :bad_request, list.inspect
    end
    assert_equal Provider::AUDIENCES, @provider.reload.audiences
  end
end
