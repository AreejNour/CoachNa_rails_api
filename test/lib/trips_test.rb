require "test_helper"
require "support/trips"

class TripsTest < ActiveSupport::TestCase
  include Trips

  test "counts each statement sent, the transaction's too" do
    assert_equal 1, trips { Provider.uncached { Provider.count } }.size
    assert_equal 2, trips { Provider.uncached { 2.times { Provider.count } } }.size
    assert_equal 3, trips { Provider.transaction(requires_new: true) { Provider.uncached { Provider.count } } }.size
  end

  test "an answer from the query cache is no trip" do
    assert_equal 1, trips { Provider.cache { 2.times { Provider.count } } }.size
  end

  test "assert_no_trips gives the block's value, and fails on a query" do
    assert_equal 3, assert_no_trips { 1 + 2 }
    assert_raises(Minitest::Assertion) { assert_no_trips { Provider.uncached { Provider.count } } }
  end
end
