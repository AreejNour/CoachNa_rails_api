require "test_helper"

class ProviderApp::ReviewStatusTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
  end

  test "bare trainer is missing gender_policy, package, and documents" do
    assert_equal %w[gender_policy package documents], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + 1 active package + all 3 docs has nothing missing" do
    @branch.update!(gender_policy: "mixed")
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )
    %w[id_front id_back certification].each do |kind|
      Document.create!(provider: @provider, kind: kind, file_path: "x")
    end

    assert_equal [], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy but no package still missing package and documents" do
    @branch.update!(gender_policy: "women")

    assert_equal %w[package documents], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + package but only 2 docs still missing documents" do
    @branch.update!(gender_policy: "mixed")
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )
    Document.create!(provider: @provider, kind: "id_front", file_path: "x")
    Document.create!(provider: @provider, kind: "id_back", file_path: "x")

    assert_equal %w[documents], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "gym kind does not require documents but requires working_hours if blank" do
    @provider.update!(kind: "gym")
    @branch.update!(gender_policy: "mixed")
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )

    # working_hours blank => gap
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "working_hours"
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "documents"
  end
end
