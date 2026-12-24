require "test_helper"
require "support/sport_documents"
require "support/documents_mark"

# A3 Task 1: the saved mark (provider_sports.documents_approved), its refresh functions and coach_takes_clients reading it.
# Each test builds rows, refreshes the academy and checks the mark, the answer of option A from scratch, and who takes
# clients. Swimming has two per-coach documents (test_helper); padel none.
class DocumentsMarkSqlTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark

  setup do
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :padel)
    @owner = member("Nour", is_owner: true, coaches: false)
    @sara = member("Sara", sports: %w[swimming padel])
    @omar = member("Omar", sports: %w[swimming])
  end

  # Members start waiting with no files; the test gives the files it needs.
  def member(name, sports: [], approval: "waiting", **attrs)
    user = @academy.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", password_hash: "x", **attrs)
    give_sports(user, *sports) if sports.any?
    user.update_columns(approval_status: approval) unless approval == "waiting"
    user
  end

  def full_set(holder, status = "approved") = SWIM_CARDS.each { |name| sport_file(holder, swimming(name), status) }
  SWIM_CARDS = [ "Lifeguard card", "Swim instructor card" ].freeze

  def refresh(provider = @academy, sports = nil)
    sql = ActiveRecord::Base.sanitize_sql([ "SELECT refresh_documents_approved(?::uuid, ?::uuid[])", provider.id, sports && "{#{sports.join(',')}}" ])
    # Never from the query cache (tests run inside the executor): the function writes.
    ActiveRecord::Base.uncached { ActiveRecord::Base.connection.select_all(sql).cast_values.first }
  end

  def swim = sport_id("swimming")
  def padel = sport_id("padel")
  def mark(sport = swim) = documents_mark(@academy.id, sport)
  def takes?(coach, sport = swim) = takes_clients_sql(@academy.id, coach.id, sport)

  def assert_agrees_with_a(sport = swim)
    assert_equal academy_set_approved_a(@academy.id, sport), mark(sport), "mark differs from option A"
  end

  test "owner coaches and holds set opens sport for waiting coach without documents" do
    @owner.update_columns(coaches: true)
    give_sports(@owner, :swimming)
    full_set(@owner)
    refresh
    assert mark
    assert_agrees_with_a
    assert takes?(@sara)
  end

  test "coach holds set owner not coaching" do
    full_set(@omar)
    refresh
    assert mark
    assert_agrees_with_a
    assert takes?(@sara)
    assert takes?(@omar)
  end

  test "nobody holds set" do
    full_set(@omar, "waiting")
    refresh
    assert_not mark
    assert_agrees_with_a
    assert_not takes?(@sara)
  end

  test "split set is not a set" do
    sport_file(@sara, swimming("Lifeguard card"), "approved")
    sport_file(@omar, swimming("Swim instructor card"), "approved")
    refresh
    assert_not mark
    assert_agrees_with_a
    assert_not takes?(@sara)
  end

  test "sport without set any not rejected coach" do
    refresh
    assert_not mark(padel)
    assert_agrees_with_a(padel)
    assert takes?(@sara, padel)
  end

  test "rejected coach never takes clients" do
    full_set(@omar)
    @sara.update_columns(approval_status: "rejected")
    refresh
    assert mark
    assert_not takes?(@sara)
    assert_not takes?(@sara, padel)
  end

  test "rejected owner is not a holder" do
    @owner.update_columns(coaches: true)
    give_sports(@owner, :swimming)
    full_set(@owner)
    @owner.update_columns(approval_status: "rejected")
    refresh
    assert_not mark
    assert_agrees_with_a
    assert_not takes?(@sara)
  end

  test "hidden only owner counts" do
    full_set(@omar)
    @academy.update_columns(show_coaches: false)
    refresh
    assert_not mark
    assert_agrees_with_a
    assert_not takes?(@sara)
    @academy.update_columns(show_coaches: true)
    refresh
    assert mark
    assert takes?(@sara)
  end

  test "hidden owner not coaching holds set" do
    full_set(@owner)
    @academy.update_columns(show_coaches: false)
    refresh
    assert mark
    assert_agrees_with_a
    assert takes?(@sara)
    assert takes?(@omar)
  end

  test "refresh returns opened sports" do
    full_set(@omar)
    assert_equal [ swim ], refresh
    assert_equal [], refresh
    assert_equal [], refresh(@academy, [ swim ])
  end

  test "refresh of sport and full refresh fix stale rows" do
    full_set(@omar)
    refresh
    ProviderSport.where(provider_id: @academy.id).update_all(documents_approved: false)
    assert_equal 1, ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT refresh_documents_approved_of_sport(?)", swim ]))
    assert mark
    ProviderSport.where(provider_id: @academy.id).update_all(documents_approved: true)
    assert_operator ActiveRecord::Base.connection.select_value("SELECT refresh_all_documents_approved()"), :>=, 1
    assert mark
    assert_not mark(padel)
    assert_empty documents_mark_differences([ @academy.id ])
  end

  test "private coach untouched" do
    trainer = give_sports(Provider.create!(kind: "trainer", name: "Coach Ali", status: "approved"), :swimming)
    assert takes_clients_sql(trainer.id, nil, swim)
  end
end
