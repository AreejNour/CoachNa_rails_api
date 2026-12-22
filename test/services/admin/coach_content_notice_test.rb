require "test_helper"

class Admin::CoachContentNoticeTest < ActiveSupport::TestCase
  setup { @coach = Coach.create!(full_name: "C", phone: "+201260000001", password_hash: "h", status: "approved") }

  test "kinds throttle independently with their own copy" do
    assert Admin::CoachContentNotice.notify!(@coach, :packages)
    assert_not Admin::CoachContentNotice.notify!(@coach, :packages)
    assert Admin::CoachContentNotice.notify!(@coach, :intake)
    assert_equal [ "Tamareeno updated your intake questions", "Tamareeno updated your packages" ],
                 OutboxMessage.where(kind: "push").map { |m| m.payload["body"]["en"] }.sort
  end

  test "title and body are language hashes for the push worker" do
    Admin::CoachContentNotice.notify!(@coach, :packages)
    payload = OutboxMessage.where(kind: "push").sole.payload
    %w[title body].each do |k|
      assert_kind_of Hash, payload[k]
      assert_equal %w[ar en], payload[k].keys.sort
      assert payload[k].values.all?(&:present?)
    end
    assert_equal "packages", payload["data"]["adminUpdate"]
  end
end
