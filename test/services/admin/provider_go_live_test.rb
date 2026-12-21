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
    @provider.provider_packages.create!(name: "Basic", session_count: 4, booking_type: "group", party_size: nil,
                                        duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)

    assert_equal [], Admin::ProviderGoLive.missing(@provider)

    branch.update!(status: "hidden")
    assert_equal %w[branch schedule], Admin::ProviderGoLive.missing(@provider)
  end

  test "a package that fits no branch is not a go-live gap, as the client listing ignores fit" do
    branch = Branch.create!(provider: @provider, name: "Zayed", status: "active", governorate: "giza", area: "sheikh_zayed")
    @provider.provider_packages.create!(name: "Basic", session_count: 12, booking_type: "group", party_size: nil,
                                        duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)
    assert_equal [], Admin::ProviderGoLive.missing(@provider)
  end
end
