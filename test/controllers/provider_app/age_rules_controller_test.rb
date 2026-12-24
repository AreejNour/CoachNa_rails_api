require "test_helper"

# B Task 1: an academy or private coach sets children's age ranges and what each may book (GET/PUT /provider/age-rules); the
# admin saves the same list on the provider page through the same orchestrator.
class ProviderApp::AgeRulesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  EXAMPLE = [
    { sportId: nil, min: 3, max: 5, private: true, group: false, withAdults: false },
    { sportId: nil, min: 6, max: 9, private: false, group: true, withAdults: false },
    { sportId: nil, min: 10, max: 12, private: true, group: true, withAdults: false },
    { sportId: nil, min: 13, max: 17, private: false, group: true, withAdults: true }
  ].freeze

  def sign_in_as(owner: true, kind: "academy", sports: %w[swimming])
    @provider = Provider.create!(name: "Acad", kind: kind, status: "approved").tap { _1.sport_ids = sports.map { |k| sport_id(k) } }
    Branch.create!(provider: @provider, name: "Main", status: "active")
    user = GymUser.create!(provider: @provider, name: "U", phone: "+201099770011", password_hash: HASH, is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(user.id)
  end

  def put_rules(rules, **more)
    put "/provider/age-rules", params: { rules: rules, **more }, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  def shown(rules) = rules.map { _1.slice("sportId", "min", "max", "private", "group", "withAdults").symbolize_keys }

  test "the owner saves the four example ranges and reads the same back" do
    sign_in_as
    put_rules(EXAMPLE)
    assert_response :ok
    assert_equal EXAMPLE, shown(response.parsed_body["data"]["rules"])

    get "/provider/age-rules", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :ok
    assert_equal EXAMPLE, shown(response.parsed_body["data"]["rules"])
    assert_equal 4, ProviderAgeRule.where(provider_id: @provider.id).count

    get "/provider/me", headers: { "Authorization" => "Bearer #{@token}" }
    assert_equal EXAMPLE, shown(response.parsed_body["data"]["provider"]["ageRules"])
  end

  test "saving replaces the whole list, and an empty list clears it" do
    sign_in_as
    put_rules(EXAMPLE)
    put_rules([ { sportId: sport_id("swimming"), min: 4, max: 8, private: true, group: true, withAdults: false } ])
    assert_response :ok
    assert_equal [ [ sport_id("swimming"), 4, 8 ] ], ProviderAgeRule.where(provider_id: @provider.id).pluck(:sport_id, :min_age, :max_age)
    assert_equal "swimming", response.parsed_body["data"]["rules"].first["sport"]
    put_rules([])
    assert_response :ok
    assert_equal 0, ProviderAgeRule.where(provider_id: @provider.id).count
  end

  test "overlapping ranges of one sport are refused with the age in both" do
    sign_in_as
    put_rules([ EXAMPLE[0].merge(min: 3, max: 6), EXAMPLE[1].merge(min: 6, max: 9) ])
    assert_response :bad_request
    assert_equal "Age 6 is in two ranges", response.parsed_body["error"]
    assert_equal 0, ProviderAgeRule.where(provider_id: @provider.id).count
  end

  test "the same ages for all sports and for one sport do not overlap" do
    sign_in_as
    put_rules([ EXAMPLE[0], EXAMPLE[0].merge(sportId: sport_id("swimming")) ])
    assert_response :ok
  end

  test "ages outside 1-17, a range upside down, or neither private nor group are refused" do
    sign_in_as
    [ EXAMPLE[0].merge(min: 0), EXAMPLE[0].merge(max: 18), EXAMPLE[0].merge(min: 6, max: 5),
      EXAMPLE[0].merge(private: false, group: false), EXAMPLE[0].merge(min: "3"), EXAMPLE[0].except(:withAdults),
      EXAMPLE[0].merge(sportId: "not-a-uuid") ].each do |rule|
      put_rules([ rule ])
      assert_response :bad_request, rule.inspect
    end
    put "/provider/age-rules", params: { rules: "x" }, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
    assert_response :bad_request
    assert_equal 0, ProviderAgeRule.where(provider_id: @provider.id).count
  end

  test "a sport the academy doesn't offer is refused" do
    sign_in_as(sports: %w[swimming])
    put_rules([ EXAMPLE[0].merge(sportId: sport_id("padel")) ])
    assert_response :conflict
    assert_equal 0, ProviderAgeRule.where(provider_id: @provider.id).count
  end

  test "a private coach sets them too" do
    sign_in_as(kind: "trainer")
    put_rules(EXAMPLE)
    assert_response :ok
  end

  test "an academy coach may not" do
    sign_in_as(owner: false)
    put_rules(EXAMPLE)
    assert_response :forbidden
    get "/provider/age-rules", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :forbidden
  end

  test "D2: the owner saves up to what age children of the other gender may come, with the rules" do
    sign_in_as
    put_rules(EXAMPLE, otherGenderMaxAge: 7)
    assert_response :ok
    assert_equal 7, response.parsed_body["data"]["otherGenderMaxAge"]
    assert_equal 7, @provider.reload.children_other_gender_max_age
    get "/provider/age-rules", headers: { "Authorization" => "Bearer #{@token}" }
    assert_equal 7, response.parsed_body["data"]["otherGenderMaxAge"]
    get "/provider/me", headers: { "Authorization" => "Bearer #{@token}" }
    assert_equal 7, response.parsed_body["data"]["provider"]["childrenOtherGenderMaxAge"]

    # Leaving it out keeps it; 13, 0 or a string are refused and nothing changes; null clears it.
    put_rules(EXAMPLE)
    assert_equal 7, @provider.reload.children_other_gender_max_age
    [ 13, 0, "7", 7.5 ].each do |bad|
      put_rules([], otherGenderMaxAge: bad)
      assert_response :bad_request, bad.inspect
    end
    assert_equal [ 7, 4 ], [ @provider.reload.children_other_gender_max_age, ProviderAgeRule.where(provider_id: @provider.id).count ]
    put_rules(EXAMPLE, otherGenderMaxAge: nil)
    assert_response :ok
    assert_nil response.parsed_body["data"]["otherGenderMaxAge"]
    assert_nil @provider.reload.children_other_gender_max_age
  end

  test "the admin saves the same list on the provider page" do
    AdminUser.create!(email: "ages@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "ages@coachna.app", password: "Secret123" }
    sign_in_as
    rows = EXAMPLE.map { |r| { sport_id: "", min: r[:min], max: r[:max], private: r[:private] ? "1" : "0", group: r[:group] ? "1" : "0", with_adults: r[:withAdults] ? "1" : "0" } }
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: rows.each_with_index.to_h { |r, i| [ i.to_s, r ] } }
    assert_redirected_to "/admin/providers/#{@provider.id}/settings"
    saved = ProviderAgeRule.where(provider_id: @provider.id).order(:min_age).pluck(:sport_id, :min_age, :max_age, :private_ok, :group_ok, :with_adults_ok)
    assert_equal EXAMPLE.map { |r| [ nil, r[:min], r[:max], r[:private], r[:group], r[:withAdults] ] }, saved

    # A blank row (the form's empty "add a range" line) is skipped; an overlap is refused and nothing changes.
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: { "0" => rows[0].merge(max: 6), "1" => rows[1], "2" => { sport_id: "", min: "", max: "" } } }
    assert_match "Age 6 is in two ranges", flash[:alert]
    assert_equal 4, ProviderAgeRule.where(provider_id: @provider.id).count

    # D2: one number field, "Children of the other gender, up to age"; empty = none.
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: { "0" => rows[0] }, other_gender_max_age: "7" }
    assert_redirected_to "/admin/providers/#{@provider.id}/settings"
    assert_equal 7, @provider.reload.children_other_gender_max_age
    # A form without the field (an older page) keeps it.
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: { "0" => rows[0] } }
    assert_redirected_to "/admin/providers/#{@provider.id}/settings"
    assert_equal 7, @provider.reload.children_other_gender_max_age
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: { "0" => rows[0] }, other_gender_max_age: "13" }
    assert flash[:alert].present?
    assert_equal 7, @provider.reload.children_other_gender_max_age
    patch "/admin/providers/#{@provider.id}/age-rules", params: { rules: { "0" => rows[0] }, other_gender_max_age: "" }
    assert_nil @provider.reload.children_other_gender_max_age
    get "/admin/providers/#{@provider.id}/settings"
    assert_select "input[name=other_gender_max_age][min='1'][max='12']"
  end
end
