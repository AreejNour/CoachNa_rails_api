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
    ProviderPackage.create!(sport_id: sport_id("swimming"), provider: provider, name: "#{kind} pack", duration_days: 30, price_piastres: 80_000,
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

  # B: a child is told, and can be booked privately, by the place's age rules on the session's date (by kind and sport).
  def child_sub(parent, years, pkg, birthday_in: -30)
    on = ClientChild.today + birthday_in
    kid = ClientChild.create!(client_id: parent.id, first_name: "Kid#{@seq}", gender: "male", date_of_birth: Date.new(on.year - years, on.month, on.day))
    sub(parent, pkg).tap { _1.update_columns(child_id: kid.id) }
    kid
  end

  def example_rules!
    [ [ 3, 5, true, false, false ], [ 6, 9, false, true, false ], [ 10, 12, true, true, false ], [ 13, 17, false, true, true ] ].each do |min, max, p, g, a|
      ProviderAgeRule.create!(provider: @provider, min_age: min, max_age: max, private_ok: p, group_ok: g, with_adults_ok: a)
    end
  end

  test "children are told by the age rules: kind, with adults, and their age on the session's date" do
    example_rules!
    grp = package("group")
    four, seven, fourteen, turning_six = client, client, client, client
    child_sub(four, 4, grp)
    child_sub(seven, 7, grp)
    child_sub(fourteen, 14, grp)
    child_sub(turning_six, 6, grp, birthday_in: 10)
    soon = 2.days.from_now
    later = 15.days.from_now
    # 4: 3-5 is private only; the one turning 6 in 10 days is still 5 in 2 days.
    assert_equal [ seven.id, fourteen.id ].sort, ids(SVC.told(provider: @provider, kind: "group", audience: "kids", now: soon))
    assert_equal [ fourteen.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "mixed", now: soon))
    assert_equal [ seven.id, fourteen.id, turning_six.id ].sort, ids(SVC.told(provider: @provider, kind: "group", audience: "kids", now: later))
  end

  test "private_clients takes a child only when a range allows private sessions" do
    example_rules!
    priv = package("private")
    four, seven = client(name: "Four"), client(name: "Seven")
    child_sub(four, 4, priv)
    child_sub(seven, 7, priv)
    names = SVC.private_clients(provider: @provider, audience: "kids").map { _1[:name] }
    assert_equal 1, names.size
    assert_match "(Four)", names.first
  end

  test "with no rules a child is told of kids sessions only; a sport's rules replace the all-sports ones" do
    grp = package("group")
    seven = client
    child_sub(seven, 7, grp)
    assert_equal [ seven.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "kids"))
    assert_empty SVC.told(provider: @provider, kind: "group", audience: "mixed")
    ProviderAgeRule.create!(provider: @provider, min_age: 3, max_age: 17, private_ok: true, group_ok: true, with_adults_ok: true)
    assert_equal [ seven.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "mixed"))
    swimming = TestSportIds.of("swimming")
    ProviderAgeRule.create!(provider: @provider, sport_id: swimming, min_age: 3, max_age: 5, private_ok: true, group_ok: false, with_adults_ok: false)
    grp.update_columns(sport_id: swimming)
    Subscription.where(client_id: seven.id).update_all(sport_id: swimming)
    assert_empty SVC.told(provider: @provider, kind: "group", audience: "kids", sport: swimming)
  end

  test "D2: boys up to the place's age are told of women-only sessions, and a coach may book them privately" do
    ProviderAgeRule.create!(provider: @provider, min_age: 3, max_age: 12, private_ok: true, group_ok: true, with_adults_ok: true)
    grp, priv = package("group"), package("private")
    six, eight = client(name: "Six"), client(name: "Eight")
    boy_six = child_sub(six, 6, grp)
    boy_eight = child_sub(eight, 8, grp)
    child_sub(six, 6, priv)
    slot = Struct.new(:starts_at, :kind, :audience, :sport_id).new(2.days.from_now, "group", "women", nil)
    refute SVC.child_may_join?(@provider, slot, boy_six)
    assert_empty SVC.told(provider: @provider, kind: "group", audience: "women")
    assert_empty SVC.private_clients(provider: @provider, audience: "women")
    @provider.update_columns(children_other_gender_max_age: 7)
    assert_equal [ six.id ], ids(SVC.told(provider: @provider, kind: "group", audience: "women"))
    assert_equal 1, SVC.private_clients(provider: @provider, audience: "women").size
    assert SVC.child_may_join?(@provider, slot, boy_six)
    refute SVC.child_may_join?(@provider, slot, boy_eight)
  end
end
