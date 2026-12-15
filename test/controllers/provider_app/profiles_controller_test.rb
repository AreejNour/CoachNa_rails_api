require "test_helper"

class ProviderApp::ProfilesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
    # password_hash is NOT NULL; use same bcrypt placeholder
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887755",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
  end

  def do_patch(params, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    patch "/provider/profile", params: params, headers: headers, as: :json
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def data = response.parsed_body["data"]

  # --- happy path

  test "PATCH with genderPolicy updates the branch and returns provider JSON" do
    do_patch({ genderPolicy: "women" })

    assert_response :ok
    assert_equal "women", data["provider"]["genderPolicy"]
    assert_equal "women", @branch.reload.gender_policy
  end

  test "PATCH with description updates the branch" do
    do_patch({ description: "A great training facility" })

    assert_response :ok
    assert_equal "A great training facility", data["provider"]["description"]
    assert_equal "A great training facility", @branch.reload.description
  end

  test "PATCH with location updates latitude and longitude on the branch" do
    do_patch({ location: { lat: 30.0, lng: 31.0 } })

    assert_response :ok
    assert_equal({ "lat" => 30.0, "lng" => 31.0 }, data["provider"]["location"])
    assert_equal 30.0, @branch.reload.latitude
    assert_equal 31.0, @branch.reload.longitude
  end

  test "PATCH with all three fields updates all three" do
    do_patch({ genderPolicy: "mixed", description: "Best gym", location: { lat: 25.0, lng: 45.0 } })

    assert_response :ok
    assert_equal "mixed",    data["provider"]["genderPolicy"]
    assert_equal "Best gym", data["provider"]["description"]
    assert_equal 25.0,       @branch.reload.latitude
  end

  # --- status guard

  test "PATCH when status is pending_review returns 409 profile not editable" do
    @provider.update!(status: "pending_review")

    do_patch({ genderPolicy: "men" })

    assert_failure :conflict, "profile not editable"
  end

  test "PATCH when status is approved returns 409 profile not editable" do
    @provider.update!(status: "approved")

    do_patch({ genderPolicy: "men" })

    assert_failure :conflict, "profile not editable"
  end

  # --- validation

  test "PATCH with invalid genderPolicy returns 400 validation failed" do
    do_patch({ genderPolicy: "alien" })

    assert_failure :bad_request, "validation failed"
  end

  # --- auth

  test "PATCH without token returns 401" do
    do_patch({ genderPolicy: "men" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  test "an approved private coach or academy changes the description, and nothing else" do
    @branch.update!(latitude: 30.0, longitude: 31.0)
    %w[trainer academy].each do |kind|
      @provider.update!(status: "approved", kind: kind)
      do_patch({ description: "About me, #{kind}" })
      assert_response :ok
      assert_equal "About me, #{kind}", data["provider"]["description"]
      [ { description: "X", location: nil }, { location: { lat: 1, lng: 2 } }, { description: "X", genderPolicy: "men" } ].each do |body|
        do_patch(body)
        assert_failure :conflict, "profile not editable"
      end
    end
    @branch.reload
    assert_equal [ "About me, academy", 30.0 ], [ @branch.description, @branch.latitude ]

    @provider.update!(kind: "gym")
    do_patch({ description: "X" })
    assert_failure :conflict, "profile not editable"
    @provider.update!(kind: "trainer", status: "pending_review")
    do_patch({ description: "X" })
    assert_failure :conflict, "profile not editable"
  end

  test "the description goes to the branch clients see when the first one is hidden" do
    @branch.update!(status: "hidden")
    open_branch = Branch.create!(provider: @provider, name: "Second", status: "active")
    do_patch({ description: "About me" })
    assert_equal [ nil, "About me" ], [ @branch.reload.description, open_branch.reload.description ]
    assert_equal "About me", data["provider"]["description"]
  end
end

class ProviderApp::ProfileLocationClearTest < ActiveSupport::TestCase
  test "null location clears the position for a trainer or academy, is refused for a gym" do
    %w[trainer academy].each do |kind|
      attrs = ProviderApp::ProfileParams.parse({ location: nil }.with_indifferent_access, kind: kind)
      assert_equal [ nil, nil ], [ attrs[:latitude], attrs[:longitude] ], kind
      attrs = ProviderApp::BranchParams.parse({ location: nil }.with_indifferent_access, require_name: false, kind: kind)
      assert_equal [ nil, nil ], [ attrs[:latitude], attrs[:longitude] ], kind
    end
    assert_raises(ApiError) { ProviderApp::ProfileParams.parse({ location: nil }.with_indifferent_access, kind: "gym") }
    assert_raises(ApiError) { ProviderApp::BranchParams.parse({ location: nil }.with_indifferent_access, require_name: false, kind: "gym") }
  end

  test "a missing location key leaves the position alone" do
    attrs = ProviderApp::BranchParams.parse({ name: "B" }.with_indifferent_access, require_name: true, kind: "trainer")
    assert_not attrs.key?(:latitude)
  end
end
