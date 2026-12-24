require "test_helper"

class ProviderPackageTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Gym", kind: "trainer", status: "incomplete")
  end

  test "active scope includes non-archived packages" do
    pkg = ProviderPackage.create!(sport_id: sport_id("swimming"),
      provider: @provider,
      name: "Monthly",
      duration_days: 30,
      price_piastres: 50_000
    )
    assert_includes ProviderPackage.active, pkg
  end

  test "active scope excludes archived packages" do
    pkg = ProviderPackage.create!(sport_id: sport_id("swimming"),
      provider: @provider,
      name: "Old Package",
      duration_days: 30,
      price_piastres: 40_000,
      archived_at: 1.day.ago
    )
    assert_not_includes ProviderPackage.active, pkg
  end
end
