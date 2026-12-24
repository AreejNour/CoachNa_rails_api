require "test_helper"

# The Bookings page for academies and private coaches (milestone 7a, owner decisions 2026-12-24): pages of 50, status chips,
# no total and no search, and a page per booking with its sessions and payments.
class Admin::TrainingBookingsTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "bookings@coachna.app", name: "Bookings", password: "Secret123")
    post "/admin/login", params: { email: "bookings@coachna.app", password: "Secret123" }
    @place = Provider.create!(name: "Nile Swim", kind: "academy", status: "approved")
  end

  @@seq = 0
  def booking(status: "active", at: Time.current, name: nil)
    @@seq += 1
    client = Client.create!(full_name: name || "Client #{@@seq}", phone: format("+20160%07d", @@seq), password_hash: "h")
    Subscription.create!(client: client, partner_type: "training", provider_id: @place.id, status: status, price_piastres: 30_000,
                         commission_percent: 10, commission_piastres: 3_000, starts_at: at, ends_at: at + 30.days, created_at: at)
  end

  test "the menu's Bookings opens the training list, newest first, 50 a page, no total" do
    51.times { |i| booking(at: Time.current - i.minutes) }
    get "/admin"
    assert_select "nav.side a[href='/admin/bookings']", /Bookings/
    get "/admin/bookings"
    assert_response :ok
    assert_select "tbody tr.clickable", 50
    assert_select ".pager a", text: /Next/
    assert_select ".pager", text: /of \d/, count: 0
    get "/admin/bookings", params: { page: 2 }
    assert_select "tbody tr.clickable", 1
    assert_select ".pager a", text: /Previous/
  end

  test "status chips narrow the list" do
    booking(status: "active", name: "Active Amr")
    booking(status: "cancelled", name: "Cancelled Cara")
    get "/admin/bookings", params: { status: "cancelled" }
    assert_select "td .name", text: "Cancelled Cara"
    assert_select "td .name", text: "Active Amr", count: 0
    assert_select ".lf a.lf-chip", minimum: 4
  end

  test "a booking's page shows the client, the place, its sessions and its payments" do
    sub = booking(name: "Sara Mohamed")
    Payment.create!(client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 30_000,
                    provider: "paymob", status: "paid", paid_at: Time.current)
    get "/admin/bookings/#{sub.id}"
    assert_response :ok
    assert_select "h1", /Sara Mohamed/
    assert_select "a[href=?]", admin_provider_path(@place)
    assert_select "h2", text: /Sessions/
    assert_select "h2", text: /Payments/
  end

  test "a seat of a group booking shows the group's payment" do
    seat = booking(name: "Friend Seat")
    gid = SecureRandom.uuid
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([ <<~SQL, gid, seat.client_id, @place.id, gid, seat.client_id, seat.id ]))
      INSERT INTO group_purchases (id, buyer_client_id, provider_id, pay_mode, status, total_piastres, language, created_at, updated_at)
        VALUES (?, ?, ?, 'all', 'buyer_paid', 60000, 'en', now(), now());
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, full_name, share_piastres, payer, subscription_id,
                                         created_at, updated_at)
        VALUES (?, 0, 'me', ?, '', 30000, 'buyer', ?, now(), now());
    SQL
    Payment.create!(client_id: seat.client_id, purpose: "group", group_purchase_id: gid, amount_piastres: 60_000, provider: "paymob",
                    status: "paid", paid_at: Time.current)
    get "/admin/bookings/#{seat.id}"
    assert_response :ok
    assert_includes response.body, "EGP 600.00"
    assert_includes response.body, "Paid as part of a group booking"
    # The payment date stays on one line in the narrow payments table.
    assert_select "button.payment-open[style*='white-space:nowrap']"
  end

  test "a booking that is not for an academy or private coach is not found here" do
    get "/admin/bookings/00000000-0000-0000-0000-000000000000"
    assert_response :not_found
  end

  test "a booking for a child names the child in the list and on its page" do
    sub = booking(name: "Parent Pat")
    child = ClientChild.create!(client_id: sub.client_id, first_name: "Omar", date_of_birth: Date.new(2018, 5, 1), gender: "male")
    sub.update_columns(child_id: child.id)
    get "/admin/bookings"
    assert_select "td small", "for Omar"
    get "/admin/bookings/#{sub.id}"
    assert_select ".sub", /for Omar/
  end

  # Quick book link M2, Task 5: a booking bought on the place's booking link says so, in the list and on its page.
  test "a link purchase shows the Via link tag in the list and on its page, an app one shows App" do
    link = booking(name: "Link Lina", at: 1.minute.ago)
    link.update!(source: "booking_link")
    app = booking(name: "App Adam", at: 2.minutes.ago)

    get "/admin/bookings"
    assert_select "tr[data-href=?] span.pill", admin_booking_path(link), text: "Via link"
    assert_select "tr[data-href=?] span.pill", admin_booking_path(app), text: "App"
    get "/admin/bookings/#{link.id}"
    assert_select ".record-head span.pill", text: "Via link"
    get "/admin/bookings/#{app.id}"
    assert_select ".record-head span.pill", text: "App"
    assert_select ".record-head span.pill", text: "Via link", count: 0
  end
end
