require "test_helper"

# A1: PATCH /provider/coach-visibility { showCoaches: } — an academy's owner shows or hides its coaches from clients.
class ProviderApp::CoachVisibilityControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(owner: true, kind: "academy")
    @provider = Provider.create!(name: "Acad", kind: kind, status: "approved")
    Branch.create!(provider: @provider, name: "Main", status: "active")
    user = GymUser.create!(provider: @provider, name: "U", phone: "+201099771122", password_hash: HASH,
                           is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(user.id)
  end

  def patch_visibility(body)
    patch "/provider/coach-visibility", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  test "the owner hides the coaches" do
    sign_in_as
    patch_visibility({ showCoaches: false })
    assert_response :ok
    assert_equal false, response.parsed_body["data"]["provider"]["showCoaches"]
    assert_equal false, @provider.reload.show_coaches
    patch_visibility({ showCoaches: true })
    assert_response :ok
    assert_equal true, @provider.reload.show_coaches
  end

  test "an academy coach who is not the owner gets 403" do
    sign_in_as(owner: false)
    patch_visibility({ showCoaches: false })
    assert_response :forbidden
    assert_equal true, @provider.reload.show_coaches
  end

  test "a private coach gets 409, academies only" do
    sign_in_as(kind: "trainer")
    patch_visibility({ showCoaches: false })
    assert_response :conflict
    assert_equal "academies only", response.parsed_body["error"]
    assert_equal true, @provider.reload.show_coaches
  end

  test "anything but a boolean gets 400" do
    sign_in_as
    [ "no", nil, 0, "false", [ false ] ].each do |bad|
      patch_visibility({ showCoaches: bad })
      assert_response :bad_request, "expected 400 for #{bad.inspect}"
    end
    patch_visibility({})
    assert_response :bad_request
    assert_equal true, @provider.reload.show_coaches
  end

  test "the provider changed since it was read gets 409" do
    sign_in_as
    writer = ProviderApp::CoachVisibilityWriter.singleton_class
    writer.alias_method(:real_save!, :save!)
    writer.define_method(:save!) { |**| raise ProviderApp::CoachVisibilityWriter::Changed }
    patch_visibility({ showCoaches: false })
    assert_response :conflict
    assert_equal "changed, try again", response.parsed_body["error"]
  ensure
    writer.alias_method(:save!, :real_save!)
    writer.remove_method(:real_save!)
  end

  test "the writer saves only the version it was given" do
    sign_in_as
    stale = "1"
    assert_raises(ProviderApp::CoachVisibilityWriter::Changed) do
      ProviderApp::CoachVisibilityWriter.save!(provider_id: @provider.id, version: stale, show: false)
    end
    assert_equal true, @provider.reload.show_coaches
    version = Provider.where(id: @provider.id).pick(Arel.sql("xmin::text"))
    ProviderApp::CoachVisibilityWriter.save!(provider_id: @provider.id, version: version, show: false)
    assert_equal false, @provider.reload.show_coaches
  end

  test "a new academy's provider JSON shows its coaches" do
    sign_in_as
    assert_equal true, ProviderApp::ProviderJson.call(@provider.reload)[:showCoaches]
  end

  # A3 Task 2 (the set check, limited to the owner): "Upload your own documents for {sport} first."
  def owner = @provider.gym_users.find_by!(is_owner: true)

  def owner_swim_cards(status = "waiting")
    SportDocument.active.where(sport_id: sport_id("swimming"), from_academy_coach: true).each do |document|
      SportDocumentFile.create!(sport_document: document, provider: @provider, gym_user: owner, file_key: "t/#{SecureRandom.uuid}.jpg", file_mime: "image/jpeg", status: status)
    end
  end

  test "hiding needs the owner's own documents for every per-coach sport" do
    sign_in_as
    give_sports(@provider, :swimming, :padel)
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    patch_visibility({ showCoaches: false })
    assert_response :conflict
    assert_equal [ "Upload your own documents for Swimming first.", [ "swimming" ] ], [ response.parsed_body["error"], response.parsed_body["sports"] ]
    assert_equal true, @provider.reload.show_coaches
    owner_swim_cards("approved")
    patch_visibility({ showCoaches: false })
    assert_response :ok
    assert_equal false, @provider.reload.show_coaches
    # The owner's approved set now holds swimming (Task 3 path 11): the mark was refreshed with the switch.
    assert ProviderSport.find_by!(provider_id: @provider.id, sport_id: sport_id("swimming")).documents_approved
  end

  test "while hidden, adding a per-coach sport needs the owner's documents" do
    sign_in_as
    give_sports(@provider, :padel)
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    patch_visibility({ showCoaches: false })
    assert_response :ok
    headers = { "Authorization" => "Bearer #{@token}" }
    patch "/provider/sports", params: { sports: %w[padel swimming] }, headers: headers, as: :json
    assert_response :conflict
    assert_equal [ "Upload your own documents for Swimming first.", [ "swimming" ] ], [ response.parsed_body["error"], response.parsed_body["sports"] ]
    assert_equal [ sport_id("padel") ], @provider.reload.sport_ids
    owner_swim_cards
    patch "/provider/sports", params: { sports: %w[padel swimming] }, headers: headers, as: :json
    assert_response :ok
    assert_equal [ sport_id("padel"), sport_id("swimming") ].sort, @provider.reload.sport_ids.sort
  end

  # Owner's decision 2026-12-23: coaches may be hidden only if the owner coaches.
  OWNER_MUST_COACH = "To hide your coaches, you need to coach too. Turn on coaching for yourself and add your documents first.".freeze

  test "hiding is refused while the owner doesn't coach" do
    sign_in_as
    owner.update_columns(coaches: false)
    patch_visibility({ showCoaches: false })
    assert_response :conflict
    assert_equal [ OWNER_MUST_COACH, true ], [ response.parsed_body["error"], @provider.reload.show_coaches ]
  end

  test "while hidden, the owner can't stop coaching" do
    sign_in_as
    patch_visibility({ showCoaches: false })
    assert_response :ok
    error = assert_raises(ApiError) { ProviderApp::AcademyCoaches.update!(Provider.find(@provider.id), owner, coaches: false) }
    assert_equal [ 409, OWNER_MUST_COACH ], [ error.status, error.message ]
    assert owner.reload.coaches
  end
end
