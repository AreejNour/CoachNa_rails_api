require "test_helper"

# Group booking (Node migration 0135): the admin sees where each client came from and every group purchase.
class Admin::GroupPurchasesControllerTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    @buyer = Client.create!(full_name: "Omar Adel", phone: "+201000000401", password_hash: "h", status: "active")
    @friend = Client.create!(full_name: "Ali Hassan", phone: "+201000000402", password_hash: nil, status: "active",
                             source: "group_booking", invited_by: @buyer)
    @place = Provider.create!(name: "Maadi Academy", kind: "academy", status: "approved")
    @group_id = SecureRandom.uuid
    sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, @group_id, @buyer.id, @place.id, @group_id, @buyer.id, @group_id, @friend.id ])
      INSERT INTO group_purchases (id, buyer_client_id, provider_id, pay_mode, status, total_piastres, language, created_at, updated_at)
        VALUES (?, ?, ?, 'split', 'buyer_paid', 70000, 'en', now(), now());
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, full_name, share_piastres, payer, created_at, updated_at)
        VALUES (?, 0, 'me', ?, '', 35000, 'buyer', now(), now());
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, full_name, phone, email, share_piastres, payer, refund_needed_at, created_at, updated_at)
        VALUES (?, 1, 'friend', ?, 'Ali Hassan', '+201000000402', 'ali@example.com', 35000, 'self', now(), now(), now());
    SQL
    ActiveRecord::Base.connection.execute(sql)
  end

  test "the clients list shows and filters by how they joined" do
    get "/admin/clients", params: { source: "group_booking" }
    assert_response :ok
    assert_includes @response.body, "Ali Hassan"
    assert_includes @response.body, "Group booking"
    assert_includes @response.body, "Not signed in yet"
    assert_not_includes @response.body, ">Omar Adel<"
  end

  test "the client page says who invited them" do
    get "/admin/clients/#{@friend.id}"
    assert_response :ok
    assert_includes @response.body, "How they joined"
    assert_includes @response.body, "invited by"
    assert_includes @response.body, "Omar Adel"
  end

  test "the group purchases list and one group" do
    get "/admin/group-purchases"
    assert_response :ok
    assert_includes @response.body, "Omar Adel"
    assert_includes @response.body, "Waiting for friends"
    assert_includes @response.body, "1 share to refund"

    get "/admin/group-purchases/#{@group_id}"
    assert_response :ok
    assert_includes @response.body, "Ali Hassan"
    assert_includes @response.body, "ali@example.com"
    assert_includes @response.body, "refund this share"

    get "/admin/group-purchases", params: { status: "done" }
    assert_not_includes @response.body, "Omar Adel"
  end

  test "an unknown group is not found" do
    get "/admin/group-purchases/#{SecureRandom.uuid}"
    assert_response :not_found
  end

  test "a flagged share is listed on the money page with a refund on the group payment, and counts as no income" do
    sub = Subscription.create!(client_id: @friend.id, partner_type: "training", provider_id: @place.id, status: "active",
                               price_piastres: 35000, commission_percent: 10, commission_piastres: 3500, starts_at: Time.current, ends_at: 1.day.from_now)
    pay = Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                          status: "paid", paid_at: Time.current, provider_ref: "txn-1")
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([
      "UPDATE group_purchase_people SET subscription_id = ? WHERE group_purchase_id = ? AND position = 1", sub.id, @group_id ]))

    get "/admin/money"
    assert_response :ok
    assert_includes @response.body, "Group shares to refund"
    assert_includes @response.body, "Ali Hassan"
    assert_includes @response.body, admin_payment_refunds_path(pay)

    # Only the buyer's own share counts: Ali's is flagged for a refund.
    shares = Admin::MoneyOverview.group_shares
    assert_equal [ 35000 ], shares.select { _1[:provider_id] == @place.id }.map { _1[:gross] }
  end

  test "a cancelled single session paid by its group flags that person's share, once" do
    sub = Subscription.create!(client_id: @buyer.id, partner_type: "training", provider_id: @place.id, status: "active",
                               price_piastres: 35000, commission_percent: 10, commission_piastres: 3500, starts_at: Time.current, ends_at: 1.day.from_now)
    Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                    status: "paid", paid_at: Time.current, provider_ref: "txn-2")
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([
      "UPDATE group_purchase_people SET subscription_id = ? WHERE group_purchase_id = ? AND position = 0", sub.id, @group_id ]))

    assert_equal({ type: "refund", amount_piastres: 35000 }, ProviderApp::CancelSettlement.flag_refund(sub, Time.current))
    assert_nil ProviderApp::CancelSettlement.flag_refund(sub, Time.current)
  end

  test "a group payment has no whole-payment refund: the client page sends to the Money page, and the service refuses it" do
    pay = Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                          status: "paid", paid_at: Time.current, provider_ref: "txn-3")
    get "/admin/clients/#{@buyer.id}"
    assert_response :ok
    assert_includes @response.body, "Group shares to refund"
    assert_not_includes @response.body, admin_payment_refunds_path(pay)

    error = assert_raises(Admin::PaymentRefund::Invalid) do
      Admin::PaymentRefund.call!(payment: pay, admin: AdminUser.first, amount_piastres: 35000, reason: "x", end_subscription: false,
                                 expected_remaining: 70000)
    end
    assert_match "one share at a time", error.message
  end

  test "income counts only the people still paid for: a refunded share and one waiting are both left out, nothing scaled" do
    pay = Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                          status: "paid", paid_at: Time.current, provider_ref: "txn-4")
    admin = AdminUser.first
    PaymentRefund.create!(payment: pay, amount_piastres: 35000, reason: "Ali", admin_user: admin)
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([
      "UPDATE group_purchase_people SET refund_needed_at = NULL, refunded_at = now(), refunded_piastres = 35000 WHERE group_purchase_id = ? AND position = 1", @group_id ]))
    # Ali was refunded whole: only Omar's share is kept, whole (not scaled by the refund).
    assert_equal [ 35000 ], Admin::MoneyOverview.group_shares.select { _1[:provider_id] == @place.id }.map { _1[:gross] }
  end

  test "a share is refunded once, all or part of it, and only while it waits for its refund" do
    pay = Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                          status: "paid", paid_at: Time.current, provider_ref: "txn-5")
    people = GroupPurchasePerson.where(group_purchase_id: @group_id).order(:position).to_a
    refund = lambda do |share, amount|
      Admin::PaymentRefund.call!(payment: pay.reload, admin: AdminUser.first, amount_piastres: amount, reason: "x", end_subscription: false,
                                 expected_remaining: pay.reload.refundable_piastres, share_id: share.id)
    end
    impl = ->(payment:, amount_piastres:) { { provider_ref: "RF-#{amount_piastres}", details: {} } }
    swap_method(PaymentGateways::Paymob, :refund!, impl) do
      # Omar's share is not flagged: nothing to refund.
      error = assert_raises(Admin::PaymentRefund::Invalid) { refund.call(people[0], 10000) }
      assert_match "not waiting for a refund", error.message
      # Ali's flagged share: part of it goes back, and the share is settled.
      refund.call(people[1], 20000)
      assert people[1].reload.refunded_at
      assert_nil people[1].refund_needed_at
      assert_equal 20000, people[1].refunded_piastres
      # A second refund on the same share is refused, even with money left on the payment.
      error = assert_raises(Admin::PaymentRefund::Invalid) { refund.call(people[1], 5000) }
      assert_match "already been refunded", error.message
    end
    assert_equal 20000, pay.reload.refunded_piastres
  end

  test "a share refunded in part (sessions not attended) counts what the place kept, its commission scaled" do
    sub = Subscription.create!(client_id: @friend.id, partner_type: "training", provider_id: @place.id, status: "active",
                               price_piastres: 36000, commission_percent: 10, commission_piastres: 3600, starts_at: Time.current, ends_at: 1.day.from_now)
    Payment.create!(client_id: @buyer.id, purpose: "group", group_purchase_id: @group_id, amount_piastres: 70000, provider: "paymob",
                    status: "paid", paid_at: Time.current, provider_ref: "txn-6")
    # Ali's 360 EGP share (6 sessions): 2 attended, the other 4 (240 EGP) given back.
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([
      "UPDATE group_purchase_people SET subscription_id = ?, payer = 'buyer', share_piastres = 36000, refund_needed_at = NULL, refunded_at = now(), refunded_piastres = 24000 " \
      "WHERE group_purchase_id = ? AND position = 1", sub.id, @group_id ]))
    ali = Admin::MoneyOverview.group_shares.find { _1[:provider_id] == @place.id && _1[:gross] == 12000 }
    assert ali, "Ali counts the 120 EGP the place kept"
    assert_equal 1200, ali[:commission]
  end
end
