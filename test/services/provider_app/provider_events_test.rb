require "test_helper"

class ProviderApp::ProviderEventsTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "pe_admin@example.com", password: "secret123", name: "Admin")
    @provider = Provider.create!(name: "Golden Trainer", status: "pending_review")
    @owner = GymUser.create!(provider: @provider, name: "Mona Ali", phone: "+201099988801", password_hash: "x",
                             is_owner: true, email: "mona@example.com")
    OutboxMessage.delete_all
  end

  def decide(action, **args)
    Admin::ProviderDecision.public_send(action, provider: @provider, admin: @admin, **args)
  end

  def pushes = OutboxMessage.where(kind: "push").map(&:payload)
  def emails = OutboxMessage.where(kind: "email").map(&:payload)

  test "each decision queues one push to the owner and one email" do
    cases = [
      [ :approve!, { commission: "20" }, "provider_home", "coach_application_approved", "pending_review" ],
      [ :suspend!, { reason: "r" }, "provider_account_inactive", "coach_suspended", nil ],
      [ :reactivate!, { reason: "r" }, "provider_home", "coach_reactivated", nil ],
      [ :deactivate!, { reason: "r" }, "provider_account_inactive", "coach_deactivated", nil ]
    ]
    cases.each do |action, args, screen, template, status|
      @provider.update!(status: status) if status
      OutboxMessage.delete_all
      decide(action, **args)

      assert_equal 1, pushes.size, action.to_s
      push = pushes.first
      assert_equal({ "type" => "provider", "id" => @owner.id }, push["recipient"])
      assert_equal screen, push.dig("data", "screen")
      assert push.dig("title", "ar").present? && push.dig("title", "en").present?
      assert_equal [ template ], emails.map { _1["template"] }
      assert_equal "mona@example.com", emails.first["to"]
    end
  end

  test "request changes and reject map to their screens and carry the reason" do
    decide(:request_changes!, reason: "fix ID")
    assert_equal "provider_needs_changes", pushes.first.dig("data", "screen")
    assert_equal "fix ID", emails.first.dig("data", "reason")

    OutboxMessage.delete_all
    @provider.update!(status: "pending_review")
    decide(:reject!, reason: "no")
    assert_equal "provider_account_inactive", pushes.first.dig("data", "screen")
    assert_equal "coach_application_rejected", emails.first["template"]
  end

  test "no provider notification row is created (push only goes to devices)" do
    assert_no_difference "Notification.count" do
      decide(:approve!, commission: "10")
    end
  end

  test "an owner without an email gets the push only" do
    @owner.update!(email: nil)
    decide(:approve!, commission: "10")

    assert_equal 1, pushes.size
    assert_empty emails
  end

  test "a failed transition queues nothing" do
    @provider.update!(status: "approved")
    assert_raises(Admin::ProviderDecision::Error) { decide(:approve!, commission: "10") }
    assert_raises(Admin::ProviderDecision::Error) { decide(:reject!, reason: "x") }
    assert_raises(Admin::ProviderDecision::Error) { decide(:suspend!, reason: " ") }

    assert_equal 0, OutboxMessage.count
  end
end
