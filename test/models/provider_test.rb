require "test_helper"

class ProviderTest < ActiveSupport::TestCase
  test "audience defaults to mixed and rejects unknown values" do
    provider = Provider.new(name: "Acme", kind: "trainer")
    assert_equal "mixed", provider.audience
    assert provider.valid?

    provider.audience = "teens"
    assert_not provider.valid?
    assert provider.errors[:audience].any?

    Provider::AUDIENCES.each do |value|
      provider.audience = value
      assert provider.valid?, "#{value} should be valid"
    end
    assert_equal %w[women men kids], Provider::LOCKED_AUDIENCES
  end
end
