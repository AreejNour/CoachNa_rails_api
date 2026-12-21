require "test_helper"

# Who is told about a new session: package holders of that kind, plus past single-session buyers.
class ProviderApp::SessionAudienceClientsTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  SVC = ProviderApp::SessionAudienceClients

  setup do
    @provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved",
                                 single_group_price_piastres: 20_000, single_private_price_piastres: nil), "swimming")
    @other = give_sports(Provider.create!(name: "Other Academy", kind: "academy", status: "approved",
                              single_group_price_piastres: 20_000, single_private_price_piastres: 30_000), "swimming")
    @seq = 0
  end

  def client(name: nil, gender: nil)
    @seq += 1
    c = Client.create!(phone: format("+2010888%05d", @seq), password_hash: HASH, full_name: name || "Client #{@seq}", email: "t#{@seq}@example.com")
    ClientHealthProfile.create!(client_id: c.id, gender: gender) if gender
    c
  end

  def package(kind, provider: @provider)
    ProviderPackage.create!(provider: provider, name: "#{kind} pack", duration_days: 30, price_piastres: 80_000,
                            session_count: 8, booking_type: kind)
  end

  def sub(client, pkg, used: 0, total: 8, ends_at: 30.days.from_now, status: "active", provider: @provider)
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: provider.id, provider_package_id: pkg&.id,
                         status: status, price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000,
                         starts_at: 10.days.ago, ends_at: ends_at, sessions_total: total, sessions_used: used)
  end

  def single(client, status: "paid", provider: @provider)
    s = Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: provider.id, provider_package_id: nil,
                             status: "active", price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500,
                             starts_at: 5.days.ago, ends_at: 2.days.ago)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: s.id, amount_piastres: 25_000,
                    provider: "paymob", status: status, paid_at: Time.current)
    s
  end

  def ids(list) = list.map { |r| r[:client_id] }.sort

  test "told includes package holders of the same kind with sessions left" do
    g = client
    p = client
    sub(g, package("group"))
    sub(p, package("private"))
    list = SVC.told(provider: @provider, kind: "group", audience: "mixed")
    assert_equal [ g.id ], ids(list)
    assert_equal :package, list.first[:source]
    assert_equal [ p.id ], ids(SVC.told(provider: @provider, kind: "private", audience: "mixed"))
  end

  test "told excludes expired, used-up and non-active subscriptions" do
    pkg = package("group")
    sub(client, pkg, ends_at: 1.day.ago)
    sub(client, pkg, used: 8)
    sub(client, pkg, status: "cancelled")
    ok = client
    sub(ok, pkg, used: 7)
    assert_equal [ ok.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "mixed"))
  end

  test "told includes past single-session buyers only when the provider sells that kind" do
    c = client
    single(c)
    list = SVC.told(provider: @provider, kind: "group", audience: "mixed")
    assert_equal [ c.id ], ids(list)
    assert_equal :single, list.first[:source]
    assert_empty SVC.told(provider: @provider, kind: "private", audience: "mixed")
  end

  test "while academies are switched off only package holders are told: the page is hidden from the others" do
    holder = client
    sub(holder, package("group"))
    single(client)
    switch_features(off: %w[academies])
    assert_equal [ holder.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "mixed"))
  end

  test "told ignores unpaid single-session attempts" do
    single(client, status: "pending")
    assert_empty SVC.told(provider: @provider, kind: "group", audience: "mixed")
  end

  test "told counts a refunded single-session buyer" do
    c = client
    single(c, status: "refunded")
    assert_equal [ c.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "mixed"))
  end

  test "told lists a client in both groups once with source package" do
    c = client
    sub(c, package("group"))
    single(c)
    list = SVC.told(provider: @provider, kind: "group", audience: "mixed")
    assert_equal 1, list.size
    assert_equal({ client_id: c.id, source: :package }, list.first)
  end

  test "women session tells women only, not men or clients with no gender" do
    pkg = package("group")
    w = client(gender: "female")
    m = client(gender: "male")
    n = client
    [ w, m, n ].each { |c| sub(c, pkg) }
    assert_equal [ w.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "women"))
    assert_equal [ m.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "men"))
    assert_equal [ m.id, n.id, w.id ].sort, ids(SVC.told(provider: @provider, kind: "group", audience: "mixed"))
    assert_equal [ m.id, n.id, w.id ].sort, ids(SVC.told(provider: @provider, kind: "group", audience: "kids"))
  end

  test "audience_ok? mirrors canBook" do
    assert SVC.audience_ok?("mixed", nil)
    assert SVC.audience_ok?("kids", "male")
    assert SVC.audience_ok?("women", "female")
    assert_not SVC.audience_ok?("women", "male")
    assert_not SVC.audience_ok?("women", nil)
    assert SVC.audience_ok?("men", "male")
    assert_not SVC.audience_ok?("men", nil)
    assert_not SVC.audience_ok?("bogus", "male")
  end

  test "other providers' clients are never told" do
    sub(client, package("group", provider: @other), provider: @other)
    single(client, provider: @other)
    assert_empty SVC.told(provider: @provider, kind: "group", audience: "mixed")
  end

  test "preview totals match told" do
    both = client
    sub(both, package("group"))
    single(both)
    sub(client, package("group"))
    single(client)
    told = SVC.told(provider: @provider, kind: "group", audience: "mixed")
    assert_equal({ total: 3, package: 2, single: 1 }, SVC.preview(provider: @provider, kind: "group", audience: "mixed"))
    assert_equal told.size, SVC.preview(provider: @provider, kind: "group", audience: "mixed")[:total]
  end

  test "private_clients lists only private-package holders with sessions left who match the audience" do
    zed = client(name: "Zed", gender: "female")
    amy = client(name: "Amy", gender: "female")
    man = client(name: "Bob", gender: "male")
    grp = client(name: "Cat", gender: "female")
    done = client(name: "Dan", gender: "female")
    priv = package("private")
    sub(zed, priv, used: 2, total: 8)
    sub(amy, priv, used: 0, total: 4)
    sub(man, priv)
    sub(grp, package("group"))
    sub(done, priv, used: 8)
    list = SVC.private_clients(provider: @provider, audience: "women")
    assert_equal %w[Amy Zed], list.map { |r| r[:name] }
    assert_equal [ 4, 6 ], list.map { |r| r[:sessions_left] }
    assert_equal [ amy.id, zed.id ], list.map { |r| r[:id] }
    assert_kind_of Time, list.first[:ends_at]
    assert_equal 3, SVC.private_clients(provider: @provider, audience: "mixed").size
  end
end
