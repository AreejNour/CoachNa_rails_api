require "test_helper"

class ProviderApp::AreasTest < ActiveSupport::TestCase
  test "LIST has the fixed governorates and area counts" do
    assert_equal %w[cairo giza], ProviderApp::Areas::LIST.keys
    assert_equal 14, ProviderApp::Areas::LIST["cairo"].size
    assert_equal 10, ProviderApp::Areas::LIST["giza"].size
  end

  test "parse accepts a matching pair" do
    assert_equal %w[cairo nasr_city], ProviderApp::Areas.parse("cairo", "nasr_city")
  end

  test "parse returns nils when both are blank" do
    assert_equal [nil, nil], ProviderApp::Areas.parse(nil, nil)
    assert_equal [nil, nil], ProviderApp::Areas.parse("", "")
  end

  test "parse rejects mismatched, unknown and one-sided input" do
    [["giza", "nasr_city"], ["alex", "x"], ["cairo", nil], [nil, "maadi"]].each do |gov, area|
      assert_raises(ApiError, "#{gov.inspect}/#{area.inspect}") { ProviderApp::Areas.parse(gov, area) }
    end
  end
end
