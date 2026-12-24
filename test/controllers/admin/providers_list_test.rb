require "test_helper"

# The Providers list in pages of 50 with rating and this month's money per row (owner decision A, 2026-12-24,
# docs/superpowers/plans/2026-12-24-admin-providers-list-data.md).
class Admin::ProvidersListTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "list@coachna.app", name: "List", password: "Secret123")
    post "/admin/login", params: { email: "list@coachna.app", password: "Secret123" }
  end

  def make(n, prefix = "Place")
    Array.new(n) { |i| Provider.create!(name: "#{prefix} #{i}", kind: "academy", status: "approved", profile_submitted_at: Time.current - i.minutes) }
  end

  def queries
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| count += 1 unless p[:name].in?(%w[SCHEMA TRANSACTION]) }
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  test "50 providers a page, with a pager that keeps the filters" do
    make(51)
    get admin_providers_path(kind: "academy")
    assert_select "tbody tr.clickable", 50
    assert_select ".pager", /Showing 1–50 of 51/
    assert_select ".pager a[href=?]", admin_providers_path(kind: "academy", page: 2)
    get admin_providers_path(kind: "academy", page: 2)
    assert_select "tbody tr.clickable", 1
    assert_select ".pager", /Showing 51–51 of 51/
  end

  test "each row shows the rating and this month's money" do
    swim = make(1, "Swim").first
    client = Client.create!(full_name: "Payer", phone: "+201599900001", password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: swim.id, status: "active", price_piastres: 25_000,
                               commission_percent: 10, commission_piastres: 2_500, starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 25_000,
                    provider: "paymob", status: "paid", paid_at: Time.current)
    TrainingReview.create!(client: client, provider: swim, rating: 4, status: "visible")
    TrainingReview.create!(client: Client.create!(full_name: "Hidden", phone: "+201599900002", password_hash: "h"), provider: swim, rating: 1, status: "hidden")

    get admin_providers_path
    assert_select "tr[data-href=?] td.rating", admin_provider_path(swim), /4\.0.*\(1\)/m
    assert_select "tr[data-href=?] td.money", admin_provider_path(swim), /EGP 250\.00/
  end

  test "the same number of queries for 3 providers and for 30" do
    make(3)
    get admin_providers_path
    few = queries { get admin_providers_path }
    make(27, "More")
    many = queries { get admin_providers_path }
    assert_equal few, many
  end
end
