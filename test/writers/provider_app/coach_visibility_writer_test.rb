require "test_helper"
require "support/documents_mark"

# A3 Task 3, path 11: hiding or showing the coaches changes who holds each set, so the writer refreshes the mark.
class ProviderApp::CoachVisibilityWriterTest < ActiveSupport::TestCase
  include DocumentsMark

  setup do
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :tennis)
    @owner = @academy.gym_users.create!(name: "Nour", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", is_owner: true, coaches: false, approval_status: "waiting")
    @omar = @academy.gym_users.create!(name: "Omar", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", coaches: true, approval_status: "waiting")
    give_sports(@omar, :swimming)
  end

  def save(show) = ProviderApp::CoachVisibilityWriter.save!(provider_id: @academy.id, version: Provider.where(id: @academy.id).pick(Arel.sql("xmin::text")), show: show)

  test "hiding drops coach set keeps owner set" do
    swim_set!(@omar)
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
    save(false)
    assert_not swim_mark(@academy), "Omar's set no longer counts while coaches are hidden"
    swim_set!(@owner)
    refresh_mark!(@academy.id)
    save(true)
    assert swim_mark(@academy)
    save(false)
    assert swim_mark(@academy), "the owner's set counts while hidden"
  end
end
