require "test_helper"

class Admin::CoachContentNoticeTest < ActiveSupport::TestCase
  setup { @coach = Coach.create!(full_name: "C", phone: "+201260000001", password_hash: "h", status: "approved") }

  test "kinds throttle independently with their own copy" do
    assert Admin::CoachContentNotice.notify!(@coach, :packages)
    assert_not Admin::CoachContentNotice.notify!(@coach, :packages)
    assert Admin::CoachContentNotice.notify!(@coach, :intake)
    assert_equal [ "CoachNa updated your intake questions", "CoachNa updated your packages" ],
                 OutboxMessage.where(kind: "push").map { |m| m.payload["body"] }.sort
  end
end
