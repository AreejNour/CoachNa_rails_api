require "test_helper"
require "support/delete_account"
require "support/crowd"

class ProviderApp::DeleteAccountContextTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
  end

  test "everything comes in one trip, for 1 session as for 100" do
    session
    assert_equal 1, trips { load_account(@owner) }.size
    99.times { |i| session(at: (i + 4).days.from_now) }
    assert_equal 1, trips { load_account(@owner) }.size
  end

  test "an owner takes the whole academy with them, coaches removed earlier too; a coach only themselves" do
    removed = member("Removed", status: "removed")
    member("Deleted", status: "removed", deleted_at: 1.day.ago)
    assert_equal [ @owner.id, @sara.id, @omar.id, removed.id ].sort, load_account(@owner).members.map(&:id).sort
    assert_equal [ @sara.id ], load_account(@sara).members.map(&:id)
  end

  test "the person comes with their password to check, the others without" do
    loaded = load_account(@owner)
    assert_equal HASH, loaded.user.password_hash
    assert_equal @provider.id, loaded.provider.id
    assert(loaded.members.none? { _1.has_attribute?(:password_hash) })
  end

  test "coming open sessions only, and whether a client holds a seat" do
    free = session
    booked = session(at: 4.days.from_now).tap { book(_1) }
    paying = session(at: 5.days.from_now).tap { book(_1, "pending_payment") }
    session(at: 1.day.ago)
    session(at: 6.days.from_now, status: "cancelled")
    omars = session(coach: @omar, at: 7.days.from_now)

    held = load_account(@owner).sessions.to_h { [ _1["id"], _1["held"] ] }
    assert_equal({ free.id => false, booked.id => true, paying.id => true, omars.id => false }, held)
    assert_equal [ free.id, booked.id, paying.id ].sort, load_account(@sara).sessions.map { _1["id"] }.sort
  end

  test "packages clients still use, with the payment that can still be refunded" do
    open = package(used: 2)
    unpaid = package(paid: nil)
    flagged = package
    Payment.where(subscription_id: flagged.id).update_all(refund_needed_at: Time.current)
    package(used: 8)
    package(ends_at: 1.day.ago)

    payments = load_account(@owner).packages.to_h { [ _1["id"], _1["payment_id"] ] }
    assert_equal [ open.id, unpaid.id, flagged.id ].sort, payments.keys.sort
    assert_equal Payment.find_by(subscription_id: open.id).id, payments[open.id]
    assert_nil payments[unpaid.id]
    assert_nil payments[flagged.id]
  end

  test "the place closing: who is booked ahead, with packages all booked and single sessions" do
    slot = session
    full = package(used: 8)
    book(slot).update_columns(subscription_id: full.id)
    book(session(coach: @omar, at: 4.days.from_now)) # @sub: a single session
    loaded = load_account(@owner)
    assert_equal [ slot.id, "Nour", "Main" ], loaded.seats.find { _1["subscription_id"] == full.id }.values_at("slot_id", "client_name", "branch_name")
    assert_equal [ full.id, @sub.id ].sort, loaded.packages.map { _1["id"] }.sort
    assert_empty load_account(@sara).seats
    assert_empty load_account(@sara).packages
  end

  test "weekly times, the catalog and who coaches here" do
    rule = weekly
    package
    loaded = load_account(@sara)
    assert_equal [ rule.id ], loaded.rules.map { _1["id"] }
    assert_equal [ @catalog.id ], loaded.catalog.map { _1["id"] }
    assert_equal [ @owner.id, @sara.id, @omar.id ].sort, loaded.coaching.map { _1["id"] }.sort
  end

  test "sports as ids: the coaches', the place's, and those of weekly times and packages" do
    @sara.sport_ids = [ sport_id("padel"), sport_id("swimming") ]
    rule = weekly(sport_id: sport_id("padel"))
    sub = package(sport: "padel")
    loaded = load_account(@sara)
    assert_equal [ sport_id("padel"), sport_id("swimming") ].sort, loaded.coaching.find { _1["id"] == @sara.id }["sport_ids"].sort
    assert_equal [ sport_id("swimming") ], loaded.place_sports
    assert_equal sport_id("padel"), loaded.rules.find { _1["id"] == rule.id }["sport_id"]
    assert_equal sport_id("padel"), loaded.packages.find { _1["id"] == sub.id }["sport_id"]
    assert_equal sport_id("swimming"), loaded.catalog.sole["sport_id"]
  end

  test "a coach leaving with the only sport of a package clients use keeps its sport in use answer" do
    with_password(@sara, @omar)
    @owner.sport_ids = [ sport_id("football") ]
    @sara.sport_ids = [ sport_id("tennis") ]
    @omar.sport_ids = [ sport_id("football") ]
    package(sport: "tennis")
    package(sport: "football")
    check = ->(user) { account_of(user).then { ProviderApp::DeleteAccountRulesValidator.call!(_1, ask_delete, ProviderApp::DeletionDateService.new(_1).call) } }
    error = assert_raises(ApiError) { check.(@sara) }
    assert_equal [ 409, "sport in use", 1 ], [ error.status, error.message, error.extra[:packages] ]
    assert_nil check.(@omar)
  end

  test "sport documents of everyone who goes, documents only with the owner" do
    sara_file, omar_file = sport_file(@sara), sport_file(@omar)
    doc = document
    assert_includes load_account(@sara).sport_files.map { _1["id"] }, sara_file.id
    assert_equal @sara.sport_document_files.ids.sort, load_account(@sara).sport_files.map { _1["id"] }.sort
    assert_empty load_account(@sara).documents
    owner = load_account(@owner)
    assert_includes owner.sport_files.map { _1["id"] }, omar_file.id
    assert_equal SportDocumentFile.where(gym_user_id: [ @owner.id, @sara.id, @omar.id ]).ids.sort, owner.sport_files.map { _1["id"] }.sort
    assert_equal [ doc.file_path ], owner.documents.map { _1["file_path"] }
  end

  test "the version of every row the save may change" do
    rule, sub = weekly, package
    payment = Payment.find_by(subscription_id: sub.id)
    versions = load_account(@owner).versions
    [ @owner, @provider, @sara, rule, sub, payment, @catalog ].each { assert versions[_1.id].present?, _1.class.name }
  end

  test "nobody when the account is not there" do
    assert_nil ProviderApp::DeleteAccountContext.load(user_id: SecureRandom.uuid, now: Time.current)
  end

  # Many other places, their coaches, branches and sessions, all booked by one client of their own.
  def crowd!
    other = Client.create!(phone: phone, password_hash: HASH, full_name: "Crowd")
    Crowd.add(other, Subscription.create!(client: other, partner_type: "training", provider_id: @provider.id, status: "active", price_piastres: 1,
                                          commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 90.days.from_now))
  end

  test "reads no whole table of branches" do
    book(session)
    crowd!
    scans = full_scans { load_account(@owner) }
    assert_not_includes scans, "branches"
    assert_equal [ "Main" ], load_account(@owner).seats.map { _1["branch_name"] }
  end
end
