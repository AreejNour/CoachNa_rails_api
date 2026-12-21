require "test_helper"

class ProviderApp::ScheduleRulesTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Svc Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Main", status: "active")
    @other_branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
  end

  test "an academy's coach only at the branches they work at; a private coach anywhere" do
    acad = give_sports(Provider.create!(name: "Acad", kind: "academy", status: "approved"), "swimming")
    main = Branch.create!(provider: acad, name: "Main", status: "active")
    zayed = Branch.create!(provider: acad, name: "Zayed", status: "active")
    sara = GymUser.create!(provider: acad, name: "Sara", phone: "+201012360001", password_hash: HASH, coaches: true, status: "active")
    sara.coach_branches.create!(branch_id: main.id)

    error = assert_raises(ApiError) { ProviderApp::ScheduleRules.require_assigned!(acad, sara.id, zayed.id) }
    assert_equal [ 409, "coach not at this branch" ], [ error.status, error.message ]
    assert_nil ProviderApp::ScheduleRules.require_assigned!(acad, sara.id, main.id)
    assert_nil ProviderApp::ScheduleRules.require_assigned!(@provider, SecureRandom.uuid, @branch.id)
  end
end
