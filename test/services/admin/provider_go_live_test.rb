require "test_helper"

class Admin::ProviderGoLiveTest < ActiveSupport::TestCase
  setup do
    @provider = give_sports(Provider.create!(name: "Captain Omar", kind: "trainer", status: "approved"), "padel")
  end

  test "a bare provider misses everything the client listing needs" do
    assert_equal %w[branch package schedule], Admin::ProviderGoLive.missing(@provider)
  end

  test "an active branch, an active session package and a published slot make it visible" do
    branch = Branch.create!(provider: @provider, name: "Zayed", status: "active", governorate: "giza", area: "sheikh_zayed")
    @provider.provider_packages.create!(sport_id: sport_id("swimming"), name: "Basic", session_count: 4, booking_type: "group", party_size: nil,
                                        duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)

    assert_equal [], Admin::ProviderGoLive.missing(@provider)

    branch.update!(status: "hidden")
    assert_equal %w[branch schedule], Admin::ProviderGoLive.missing(@provider)
  end

  test "a package that fits no branch is not a go-live gap, as the client listing ignores fit" do
    branch = Branch.create!(provider: @provider, name: "Zayed", status: "active", governorate: "giza", area: "sheikh_zayed")
    @provider.provider_packages.create!(sport_id: sport_id("swimming"), name: "Basic", session_count: 12, booking_type: "group", party_size: nil,
                                        duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)
    assert_equal [], Admin::ProviderGoLive.missing(@provider)
  end

  # A4 Task 9: an academy goes live only with someone who can run its sessions: a coaching member who is neither removed nor
  # rejected, the owner coaching included.
  test "an academy with times nobody runs yet needs a coach who can run sessions, or the owner coaching" do
    academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", schedule_by: "branch"), "swimming")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201055501001", is_owner: true, status: "active", coaches: false)
    branch = Branch.create!(provider: academy, name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    academy.provider_packages.create!(sport_id: sport_id("swimming"), name: "Basic", session_count: 4, booking_type: "group", party_size: nil,
                                      duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: academy, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true, coach_id: nil)
    # A3: the academy's swimming set is approved, so a time with no coach takes clients.
    ProviderSport.where(provider_id: academy.id).update_all(documents_approved: true)
    assert_equal %w[coach], Admin::ProviderGoLive.missing(academy)
    assert_equal "Add a coach who can run sessions, or coach yourself.", Admin::ProviderGoLive::MESSAGES["coach"]

    sara = give_sports(GymUser.create!(provider: academy, name: "Sara", phone: "+201055501002", status: "invited", approval_status: "rejected"), "swimming")
    assert_equal %w[coach], Admin::ProviderGoLive.missing(academy), "a rejected coach can't run sessions"
    sara.update!(approval_status: "waiting", status: "removed")
    assert_equal %w[coach], Admin::ProviderGoLive.missing(academy), "nor a removed one"
    sara.update!(status: "invited")
    assert_equal [], Admin::ProviderGoLive.missing(academy), "a coach not rejected can"

    sara.update!(status: "removed")
    owner.update!(coaches: true)
    assert_equal [], Admin::ProviderGoLive.missing(academy), "the owner coaching can"
  end
end
