require "test_helper"

# The patient (client) page's Account section: identity, verification dates, birth date and gender,
# Cairo times, last sign-in, notification devices, addresses and an at-a-glance summary.
class Admin::ClientAccountViewTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    @client = Client.create!(full_name: "Sara Mohamed", phone: "+201012345678", email: "sara@example.com",
                             password_hash: "h", status: "active",
                             phone_verified_at: Time.utc(2026, 11, 12, 12, 0),
                             email_verified_at: Time.utc(2026, 11, 13, 12, 0),
                             created_at: Time.utc(2026, 11, 12, 12, 2))
  end

  def account
    css_select("#client-account").first
  end

  test "shows name, status, verification dates and Cairo join time" do
    get admin_client_path(@client)
    text = account.text
    assert_includes text, "Sara Mohamed"
    assert_includes text, "Active"
    assert_includes text, "verified 12 Nov 2026"
    assert_includes text, "verified 13 Nov 2026"
    assert_includes text, "12 Nov 2026 14:02" # 12:02 UTC in Cairo (UTC+2 in November)
  end

  test "shows date of birth with age and gender from the health profile" do
    ClientHealthProfile.create!(client_id: @client.id, date_of_birth: Date.new(1995, 3, 12), gender: "female")
    get admin_client_path(@client)
    text = account.text
    age = Date.current.year - 1995 - (Date.current < Date.new(Date.current.year, 3, 12) ? 1 : 0)
    assert_includes text, "12 Mar 1995 (#{age})"
    assert_includes text, "Female"
  end

  test "missing optional data shows dashes, not errors" do
    get admin_client_path(@client)
    assert_response :ok
    text = account.text
    assert_includes text, "Date of birth"
    assert_includes text, "No saved addresses"
    assert_includes text, "No devices"
    assert_includes text, "Never" # last sign-in
  end

  test "shows last sign-in, devices and addresses (default first, deleted hidden)" do
    ClientRefreshToken.create!(client_id: @client.id, token: "t1", expires_at: 30.days.from_now,
                               created_at: Time.utc(2026, 11, 30, 19, 15))
    DeviceToken.create!(owner_type: "client", owner_id: @client.id, token: "ExponentPushToken[a]", platform: "ios", language: "ar")
    DeviceToken.create!(owner_type: "client", owner_id: @client.id, token: "ExponentPushToken[b]", platform: "android", language: "en")
    ClientAddress.create!(client_id: @client.id, label: "Work", latitude: 29.96, longitude: 31.25, area: "Maadi")
    ClientAddress.create!(client_id: @client.id, label: "Home", latitude: 30.05, longitude: 31.33, area: "Nasr City",
                          street: "10 Abbas St", building: "5", floor: "3", apartment: "12", is_default: true)
    ClientAddress.create!(client_id: @client.id, label: "Old", latitude: 30, longitude: 31, area: "Gone",
                          deleted_at: Time.current)
    get admin_client_path(@client)
    text = account.text
    assert_includes text, "30 Nov 2026 21:15"
    assert_includes text, "2 devices"
    assert_includes text, "iOS"
    assert_includes text, "Android"
    assert_includes text, "Home"
    assert_includes text, "Nasr City"
    assert_includes text, "Work"
    refute_includes text, "Gone"
    assert_operator text.index("Nasr City"), :<, text.index("Maadi")
    assert_select "#client-account a[href^='https://www.google.com/maps']"
  end

  test "at a glance shows current coach, total paid and review count" do
    coach = Coach.create!(full_name: "Ebrahim Ali", phone: "+201000000501", password_hash: "h", status: "approved")
    sub = Subscription.create!(client: @client, coach: coach, status: "active", price_piastres: 100_000,
                               commission_percent: 10, commission_piastres: 10_000,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 80_000, provider: "paymob", status: "paid")
    CoachReview.create!(client_id: @client.id, coach_id: coach.id, rating: 5, body: "Great", status: "visible")
    get admin_client_path(@client)
    text = account.text
    assert_includes text, "Ebrahim Ali"
    assert_includes text, "EGP 800"
    assert_includes text, "1 review"
  end
end
