require "test_helper"

# B: whether a place may save these age rules (no database: the context's loaded data only).
class ProviderApp::AgeRulesRulesValidatorTest < ActiveSupport::TestCase
  V = ProviderApp::AgeRulesRulesValidator
  Rule = ProviderApp::AgeRulesInputValidator::Rule
  Input = ProviderApp::AgeRulesInputValidator::Input

  def context(kind, sports = [ "s1" ]) = ProviderApp::AgeRulesContext::Loaded.new(place: { "id" => "p", "kind" => kind, "status" => "approved" }, sport_ids: sports, rules: [])
  def input(sport = nil) = Input.new(rules: [ Rule.new(sport_id: sport, min: 3, max: 5, private_ok: true, group_ok: true, with_adults_ok: false) ])

  test "academies and private coaches only" do
    assert_nil V.call!(context("academy"), input)
    assert_nil V.call!(context("trainer"), input)
    error = assert_raises(ApiError) { V.call!(context("other"), input) }
    assert_equal [ 403, "age rules not available" ], [ error.status, error.message ]
  end

  test "a sport the place doesn't offer is a 409, and no place a 404" do
    assert_equal 409, assert_raises(ApiError) { V.call!(context("academy"), input("s2")) }.status
    assert_equal 404, assert_raises(ApiError) { V.call!(nil, input) }.status
  end
end
