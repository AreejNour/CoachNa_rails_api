require "test_helper"

# The words, screens and emails are Node's (src/notify/catalog/places.ts, tested there against what Rails sent before); this is
# who is told, and what the request says.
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

  def requests = OutboxMessage.where(kind: "notify").where("payload->>'type' LIKE 'place.%'").map(&:payload)

  test "each decision queues one notice to the owner: in-app, push and email" do
    cases = [
      [ :approve!, { commission: "20" }, "place.approved", {}, "pending_review" ],
      [ :suspend!, { reason: "r" }, "place.suspended", { "reason" => "r" }, nil ],
      [ :reactivate!, { reason: "r" }, "place.reactivated", { "reason" => "r" }, nil ],
      [ :deactivate!, { reason: "r" }, "place.deactivated", { "reason" => "r" }, nil ]
    ]
    cases.each do |action, args, type, facts, status|
      @provider.update!(status: status) if status
      OutboxMessage.delete_all
      decide(action, **args)

      assert_equal [ [ type, %w[in_app push email], { "type" => "provider", "id" => @owner.id }, { "providerId" => @provider.id }, facts ] ],
                   requests.map { _1.values_at("type", "channels", "to", "refs", "facts") }, action.to_s
      assert_equal 0, OutboxMessage.where(kind: %w[push email]).count, "#{action}: no push or email of its own"
    end
  end

  test "request changes and reject carry the reason" do
    decide(:request_changes!, reason: "fix ID")
    assert_equal [ "place.needs_changes", { "reason" => "fix ID" } ], requests.first.values_at("type", "facts")

    OutboxMessage.delete_all
    @provider.update!(status: "pending_review")
    decide(:reject!, reason: "no")
    assert_equal [ "place.rejected", { "reason" => "no" } ], requests.first.values_at("type", "facts")
  end

  test "a gym is never told it is hidden, and Rails writes no notification row" do
    @provider.update!(kind: "gym")
    assert_no_difference "Notification.count" do
      decide(:approve!, commission: "10")
    end
    assert_equal({}, requests.sole["facts"])
  end

  test "a place without an owner: nothing is queued" do
    @owner.update!(is_owner: false)
    decide(:approve!, commission: "10")
    assert_empty requests
  end

  test "a failed transition queues nothing" do
    @provider.update!(status: "approved")
    assert_raises(Admin::ProviderDecision::Error) { decide(:approve!, commission: "10") }
    assert_raises(Admin::ProviderDecision::Error) { decide(:reject!, reason: "x") }
    assert_raises(Admin::ProviderDecision::Error) { decide(:suspend!, reason: " ") }

    assert_equal 0, OutboxMessage.count
  end
end
