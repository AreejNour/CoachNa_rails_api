require "test_helper"

class Admin::NumbersTest < ActiveSupport::TestCase
  test "plain reads Arabic digits and separators" do
    assert_equal "1200.5", Admin::Numbers.plain("١٢٠٠٫٥")
    assert_equal "1200", Admin::Numbers.plain("١٬٢٠٠")
    assert_equal "1200", Admin::Numbers.plain("1,200")
    assert_equal "1200000.5", Admin::Numbers.plain("1,200,000.5")
    assert_equal "1.5", Admin::Numbers.plain("1,5")
    assert_equal "12.50", Admin::Numbers.plain("12,50")
    assert_equal "12", Admin::Numbers.plain("۱۲")
  end

  test "plain refuses other commas" do
    [ "1,2345", "1,23,4", "1,5.5", "12,", ",", "1,200,5" ].each { |text| assert_nil Admin::Numbers.plain(text), text }
  end

  test "piastres" do
    assert_equal 15_050, Admin::Numbers.piastres("١٥٠٫٥")
    assert_equal 120_000, Admin::Numbers.piastres("1,200")
    assert_nil Admin::Numbers.piastres("  ")
    [ "NaN", "Infinity", "1e5", "12.345", "-5", "abc", "0x10" ].each do |bad|
      assert_raises(ArgumentError, bad) { Admin::Numbers.piastres(bad) }
    end
    assert_raises(ArgumentError) { Admin::Numbers.piastres("1000001") }
  end

  test "percent takes 0 to 100 with at most two decimals" do
    assert_equal BigDecimal("12.5"), Admin::Numbers.percent("١٢٫٥")
    assert_equal 100, Admin::Numbers.percent("100")
    [ "12.345", "0x1F", "1_0", "1e1", "100.01", "101", "-1", "" ].each do |bad|
      assert_raises(ArgumentError, bad) { Admin::Numbers.percent(bad) }
    end
  end
end
