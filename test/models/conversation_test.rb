require "test_helper"

class ConversationTest < ActiveSupport::TestCase
  setup do
    @client = Client.create!(phone: "+201012349001", password_hash: "h", full_name: "Cl")
    @provider = Provider.create!(name: "Acme Academy", kind: "academy", status: "approved")
    @coach = Coach.create!(phone: "+201012349002", password_hash: "h", full_name: "Coach")
    pkg = @coach.coach_packages.create!(name: "P", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    @sub = Subscription.create!(client_id: @client.id, coach_id: @coach.id, package_id: pkg.id, status: "active",
                                price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                                starts_at: Time.current, ends_at: 30.days.from_now)
  end

  test "kind defaults to nutrition and the scopes split the two kinds" do
    nutrition = Conversation.create!(subscription: @sub)
    training = Conversation.create!(kind: "training", client: @client, provider: @provider)

    assert_equal "nutrition", nutrition.kind
    assert_equal [ nutrition ], Conversation.nutrition.to_a
    assert_equal [ training ], Conversation.training.to_a
    assert_nil training.subscription
    assert_equal @provider, training.provider
  end

  test "the database keeps each kind to its own shape" do
    assert_raises(ActiveRecord::StatementInvalid) { Conversation.create!(kind: "training", client: @client) }
    assert_raises(ActiveRecord::StatementInvalid) { Conversation.create!(kind: "nutrition") }
  end

  test "staff messages and staff read cursors are stored" do
    training = Conversation.create!(kind: "training", client: @client, provider: @provider)
    Message.create!(conversation: training, sender_type: "staff", sender_id: SecureRandom.uuid, body: "hi",
                    sent_at: Time.current)
    staff = GymUser.create!(provider: @provider, name: "Captain", phone: "+201006669999", password_hash: "h",
                            is_owner: true)
    ConversationStaffRead.create!(conversation: training, gym_user: staff, last_read_at: Time.current)

    assert_equal 1, training.messages.where(sender_type: "staff").count
    assert_equal 1, training.staff_reads.count
  end
end
