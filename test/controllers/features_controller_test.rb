require "test_helper"

class FeaturesControllerTest < ActionDispatch::IntegrationTest
  test "anyone gets the six switches, a missing one as off" do
    switch_features(off: %w[gyms nutrition healthy_food])
    AppFeature.delete("meal_calcs")
    get "/auth/features"

    assert_response :ok
    assert_equal({ "academies" => true, "private_coaches" => true, "gyms" => false, "nutrition" => false, "meal_calcs" => false,
                   "healthy_food" => false },
                 response.parsed_body.dig("data", "features"))
  end
end
