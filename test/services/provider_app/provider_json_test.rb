require "test_helper"

# Quick book link M2, Task 2: the place's booking link in the provider data (GET /provider/me and the sign-in answers).
class ProviderApp::ProviderJsonTest < ActiveSupport::TestCase
  BASE = "https://tamareeno.web.app/b/".freeze

  def place(kind:, slug: "sea-swim-qx")
    provider = Provider.create!(name: "Sea Swim Qx", kind: kind, status: "approved", link_slug: slug, commission_percent: 15)
    Branch.create!(provider: provider, name: "Main", status: "active")
    provider
  end

  def member(provider, owner:)
    GymUser.create!(provider: provider, name: "U", phone: "+2010997#{rand(10**5).to_s.rjust(5, '0')}", password_hash: "x",
                    is_owner: owner, status: "active")
  end

  test "an academy owner and a private coach get the link" do
    academy = place(kind: "academy")
    owner = member(academy, owner: true)
    trainer = place(kind: "trainer", slug: "sea-swim-coach-qx")

    assert_equal "#{BASE}sea-swim-qx", ProviderApp::ProviderJson.call(academy.reload)[:linkUrl]
    assert_equal "#{BASE}sea-swim-qx", ProviderApp::ProviderJson.for_member(academy.reload, owner)[:linkUrl]
    assert_equal "#{BASE}sea-swim-coach-qx", ProviderApp::ProviderJson.call(trainer.reload)[:linkUrl]
  end

  test "a place with no slug gets null" do
    provider = place(kind: "trainer", slug: nil)

    json = ProviderApp::ProviderJson.call(provider.reload)
    assert json.key?(:linkUrl)
    assert_nil json[:linkUrl]
  end

  test "an academy coach gets the link and still none of the owner-only fields" do
    academy = place(kind: "academy")
    coach = member(academy, owner: false)

    json = ProviderApp::ProviderJson.for_member(academy.reload, coach)
    assert_equal "#{BASE}sea-swim-qx", json[:linkUrl]
    assert_equal %i[id kind name status sports audience audiences peopleOfDetermination ageRules linkUrl].sort, json.keys.sort
  end
end
