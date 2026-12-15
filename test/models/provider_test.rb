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
  end

  test "audiences keep their order and the single audience follows" do
    provider = Provider.create!(name: "Types", kind: "academy", status: "approved")
    assert_equal Provider::AUDIENCES, provider.audiences
    provider.update!(audiences: %w[kids women kids])
    assert_equal [ %w[women kids], "mixed" ], [ provider.reload.audiences, provider.audience ]
    provider.update!(audiences: %w[men])
    assert_equal "men", provider.reload.audience
    provider.update!(audience: "kids")
    assert_equal %w[kids], provider.reload.audiences
    provider.update!(audience: "mixed")
    assert_equal Provider::AUDIENCES, provider.reload.audiences
    provider.audiences = []
    assert_not provider.valid?
    provider.audiences = %w[women teens]
    assert_not provider.valid?
  end

  test "branch is the oldest one clients can see; a gym's is its oldest" do
    provider = Provider.create!(name: "Branches", kind: "trainer", status: "approved")
    hidden = Branch.create!(provider: provider, name: "First", status: "hidden", created_at: 3.days.ago)
    assert_equal hidden, provider.branch
    open_branch = Branch.create!(provider: provider, name: "Second", status: "active", created_at: 2.days.ago)
    Branch.create!(provider: provider, name: "Third", status: "active")
    assert_equal open_branch, provider.branch
    provider.update!(kind: "gym")
    assert_equal hidden, provider.branch
  end
end
