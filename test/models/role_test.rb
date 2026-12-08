require "test_helper"

class RoleTest < ActiveSupport::TestCase
  test "seed_system! creates Manager and Staff idempotently" do
    provider = Provider.create!(name: "Acme", kind: "academy", status: "incomplete")
    Role.seed_system!(provider)
    Role.seed_system!(provider)
    names = provider.roles.reload.pluck(:name).sort
    assert_equal ["Manager", "Staff"], names
  end
end
