require "test_helper"

class CoachApp::FormRulesTest < ActiveSupport::TestCase
  test "email is trimmed and lowercased" do
    assert_equal "ali@x.com", CoachApp::Input.email("  Ali@X.com ")
  end

  test "passwords over 72 bytes are refused as too long" do
    error = assert_raises(ApiError) { CoachApp::Input.password("a" * 73) }
    assert_equal [ 400, "password too long" ], [ error.status, error.message ]
    assert_equal "a" * 72, CoachApp::Input.password("a" * 72)
    assert_raises(ApiError) { CoachApp::Input.password("é" * 37) }
  end

  test "clean_text drops null bytes and counts a Windows line break once" do
    assert_equal "a\nb", CoachApp::Input.clean_text("a\r\nb\0")
  end

  test "a blank or null description clears it" do
    assert_nil ProviderApp::ProfileFieldParams.description(nil)
    assert_nil ProviderApp::ProfileFieldParams.description("  ")
    assert_nil CoachApp::Packages.send(:valid_description, " ")
  end

  test "ApiError field is internal" do
    error = assert_raises(ApiError) { CoachApp::Input.field(:name) { CoachApp::Input.invalid! } }
    assert_equal :name, error.field
    assert_empty error.extra
  end

  test "custom food macros must add up to 100 g or less" do
    coach = Coach.create!(full_name: "C", phone: "+201200000001", password_hash: "h")
    base = { "nameAr" => "ا", "nameEn" => "A", "group" => "carb", "weightBasis" => "raw" }
    assert_raises(ApiError) { CoachApp::Foods.create_custom!(coach, base.merge("proteinPer100" => 50, "carbsPer100" => 40, "fatPer100" => 11)) }
    assert_raises(ApiError) { CoachApp::Foods.create_custom!(coach, base.merge("proteinPer100" => 5, "carbsPer100" => 4)) }
    food = CoachApp::Foods.create_custom!(coach, base.merge("proteinPer100" => 50, "carbsPer100" => 40, "fatPer100" => 10))
    assert_raises(ApiError) { CoachApp::Foods.update_custom!(coach, food.id, { "fatPer100" => 11 }) }
  end

  test "refund reason is cleaned before it is counted" do
    reason = "a\r\n" * 250
    assert_equal "a\n" * 249 + "a", Admin::ReasonText.clean(reason)
  end
end
