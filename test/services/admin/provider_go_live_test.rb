require "test_helper"

class Admin::ProviderGoLiveTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Captain Omar", kind: "trainer", status: "approved", sports: [ "padel" ])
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

  test "a package that fits no branch is a package_fit gap, a partial fit or no times is not" do
    branch = Branch.create!(provider: @provider, name: "Zayed", status: "active", governorate: "giza", area: "sheikh_zayed")
    pk = @provider.provider_packages.create!(name: "Basic", session_count: 12, booking_type: "group", party_size: nil,
                                             duration_days: 30, price_piastres: 25_000)
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: "private", weekday: 0, start_time: "18:00",
                             end_time: "19:00", published: true)
    assert_equal [], Admin::ProviderGoLive.missing(@provider)

    AvailabilityRule.create!(provider: @provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)
    assert_equal %w[package_fit], Admin::ProviderGoLive.missing(@provider)

    other = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    [ 0, 2, 4 ].each do |d|
      AvailabilityRule.create!(provider: @provider, branch: other, kind: "group", weekday: d, start_time: "18:00",
                               end_time: "19:00", capacity: 12, published: true)
    end
    assert_equal [], Admin::ProviderGoLive.missing(@provider)

    pk.update!(archived_at: Time.current)
    assert_equal %w[package], Admin::ProviderGoLive.missing(@provider)
  end
end
