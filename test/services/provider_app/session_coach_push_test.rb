require "test_helper"

class ProviderApp::SessionCoachPushTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012370001", password_hash: HASH, status: "active")
    at = Time.utc(2030, 12, 15, 15, 0)
    @slot = SessionSlot.create!(provider: @academy, branch: @branch, kind: "private", coach_id: @sara.id,
                                starts_at: at, ends_at: at + 1.hour, capacity: 1)
  end

  def push!(coach)
    ProviderApp::SessionCoachPush.call!(coach, @slot, actor: @owner, title: { ar: "ت", en: "T" }, type: "test")
  end

  test "pushes an active coach" do
    assert_difference -> { OutboxMessage.where(kind: "push").count }, 1 do
      push!(@sara)
    end
  end

  test "does not push a removed coach" do
    @sara.update!(status: "removed")
    assert_no_difference -> { OutboxMessage.where(kind: "push").count } do
      push!(@sara)
    end
  end
end
