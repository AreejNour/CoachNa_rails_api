require "test_helper"

# Packages per branch, Task 5: in branch mode a package counts for going live only while its branch is open; one package at
# one open branch is enough (owner, 2026-12-24).
class ProviderApp::PackagesByGoLiveTest < ActiveSupport::TestCase
  setup do
    @provider = give_sports(Provider.create!(name: "Two places", kind: "trainer", status: "approved", packages_by: "branch"), "swimming")
    @maadi = Branch.create!(provider: @provider, name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    @zayed = Branch.create!(provider: @provider, name: "Zayed", status: "active", governorate: "giza", area: "sheikh_zayed")
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @maadi, kind: "group", weekday: 0,
                             start_time: "18:00", end_time: "19:00", capacity: 12, published: true)
  end

  def package_at(branch)
    @provider.provider_packages.create!(sport_id: sport_id("swimming"), name: "Basic", session_count: 4, booking_type: "group",
                                        duration_days: 30, price_piastres: 25_000, branch: branch)
  end

  def gaps = [ Admin::ProviderGoLive.missing(@provider), ProviderApp::ReviewStatus.missing(@provider) ]

  test "the only package at a hidden branch is a package gap" do
    package_at(@zayed)
    @zayed.update!(status: "hidden")
    admin, review = gaps
    assert_includes admin, "package"
    assert_includes review, "package"
  end

  test "one package at one open branch is enough, other branches need none" do
    package_at(@maadi)
    admin, review = gaps
    assert_not_includes admin, "package"
    assert_not_includes review, "package"
  end

  test "academy mode: a package with no branch still counts" do
    @provider.update!(packages_by: "academy")
    package_at(nil)
    admin, review = gaps
    assert_not_includes admin, "package"
    assert_not_includes review, "package"
  end
end
