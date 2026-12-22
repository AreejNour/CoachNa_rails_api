require "test_helper"
require "support/delete_account"
require "support/crowd"

# The mapper and the writer: from what the services decided to the rows saved.
class ProviderApp::DeleteAccountWriterTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
  end

  # Read, decide and map, as the orchestrator does.
  def rows_for(user)
    account = account_of(user)
    stopped = ProviderApp::WeeklyTimeService.new(account).stop
    assert_no_trips do
      ProviderApp::DeleteAccountMapper.call(account, erase: ProviderApp::AccountService.new(account).erase, stopped: stopped,
                                                     clear: ProviderApp::SessionService.new(account).clear_ahead(stopped: stopped),
                                                     packages: ProviderApp::PackageService.new(account).after_delete)
    end
  end

  def save(rows) = ProviderApp::DeleteAccountWriter.save!(rows)

  test "the owner's account goes with the whole place" do
    rule = weekly
    empty = session(rule)
    sub = package(used: 2)
    payment = Payment.find_by(subscription_id: sub.id)
    sport_file(@sara)
    document
    ProviderRefreshToken.create!(gym_user_id: @sara.id, token: "t-#{SecureRandom.hex}", expires_at: 1.day.from_now)
    DeviceToken.create!(owner_type: "provider", owner_id: @owner.id, token: "d-#{SecureRandom.hex}", platform: "android", language: "en")
    save(rows_for(@owner))

    assert_equal "deleted", @provider.reload.status
    [ @owner, @sara, @omar ].each(&:reload).each do |person|
      assert_equal [ "removed", Time.current, nil, nil, "deleted-#{person.id}" ], [ person.status, person.deleted_at, person.password_hash, person.email, person.phone ]
    end
    assert_equal "Sara", @sara.name
    assert_not rule.reload.published
    assert_equal "cancelled", empty.reload.status
    assert_equal "cancelled", sub.reload.status
    assert_equal Time.current, payment.reload.refund_needed_at
    assert_equal 0, ProviderRefreshToken.where(gym_user_id: @sara.id).count + DeviceToken.where(owner_id: @owner.id).count
    assert_equal 0, SportDocumentFile.where(gym_user_id: [ @owner.id, @sara.id, @omar.id ]).count + Document.where(provider_id: @provider.id).count
    assert_equal "deleted", ProviderStatusChange.where(provider_id: @provider.id).sole.to_status
    note = Notification.where(recipient_type: "client", recipient_id: @client.id).sole
    assert_equal [ "provider_closed", "Your package with Place has ended" ], [ note.type, note.title_en ]
    assert_equal note.id, OutboxMessage.where(kind: "push").sole.payload["notificationId"]
  end

  test "booked sessions go with the place: cancelled, the money flagged, and the client told everywhere" do
    @client.update!(email: "nour@example.com")
    slot = session
    sub = package(used: 8)
    book(slot).update_columns(subscription_id: sub.id)
    save(rows_for(@owner))

    assert_equal [ "cancelled", @owner.id ], [ slot.reload.status, slot.cancelled_by ]
    assert_equal "cancelled", sub.reload.status
    assert_equal Time.current, Payment.find_by(subscription_id: sub.id).refund_needed_at
    assert_equal "Your coming sessions were cancelled", Notification.where(recipient_id: @client.id).sole.title_en
    sent = OutboxMessage.all.index_by(&:kind)
    assert_equal %w[notify push], sent.keys.sort
    # The email and WhatsApp go as one request; Node's session.cancelled.closed says why (src/notify/catalog/sessions.ts).
    request = sent["notify"].payload
    assert_equal [ "session.cancelled.closed", %w[email whatsapp], { "type" => "client", "id" => @client.id }, { "slotId" => slot.id } ],
                 request.values_at("type", "channels", "to", "refs")
    assert_equal({ "startsAt" => slot.starts_at.utc.iso8601(3), "coachId" => slot.coach_id, "branchName" => "Main", "providerName" => "Place" }.compact, request["facts"])
  end

  test "a private coach's booked clients are told without their name or their branch's" do
    make_place(kind: "trainer")
    @provider.update!(name: "Lina Hassan")
    @main.update!(name: "Lina's pool")
    @client.update!(email: "nour@example.com")
    session(coach: nil).tap { book(_1) }
    save(rows_for(@owner))
    said = OutboxMessage.all.map { _1.payload.to_json }.join
    assert_not_includes said, "Lina"
    assert_equal %w[notify push], OutboxMessage.pluck(:kind).sort
    assert_equal({ "unnamed" => true }, OutboxMessage.find_by(kind: "notify").payload["facts"].slice("unnamed", "branchName", "providerName"))
  end

  test "a payment that lands between the read and the save is not lost" do
    slot = session
    booking = book(slot, "pending_payment")
    @sub.update_columns(status: "pending_payment")
    rows = rows_for(@owner)
    booking.update_columns(status: "booked")
    @sub.update_columns(status: "active")
    assert_raises(ProviderApp::DeleteAccountWriter::Changed) { save(rows) }
    assert_equal [ "approved", "open" ], [ @provider.reload.status, slot.reload.status ]
  end

  test "a session the hourly job adds meanwhile stops it, for a coach as for an owner" do
    rows = rows_for(@sara), rows_for(@owner)
    session(weekly)
    rows.each { |each| assert_raises(ProviderApp::DeleteAccountWriter::Changed) { save(each) } }
    assert_equal "active", @sara.reload.status
  end

  test "a mark of the phone is kept only for the owner of a place CoachNa had closed" do
    mark = ProviderApp::PhoneMark.of(@owner.phone)
    @provider.update!(status: "suspended")
    save(rows_for(@owner))
    assert_equal [ mark, nil ], [ @owner.reload.blocked_phone_mark, @sara.reload.blocked_phone_mark ]
    assert_not_includes mark, @owner.phone.delete("+")
  end

  test "an academy coach goes alone, and the owner hears it" do
    own = session(weekly)
    given = session(weekly(coach: @omar, weekday: 1), coach: @sara, at: 5.days.from_now)
    save(rows_for(@sara))

    assert_equal [ "removed", "approved" ], [ @sara.reload.status, @provider.reload.status ]
    assert_equal "active", @omar.reload.status
    assert_not SessionSlot.exists?(own.id)
    assert_equal "cancelled", given.reload.status
    assert_equal [ @owner.id, "Sara left the academy" ], Notification.where(type: "coach_left").sole.then { [ _1.recipient_id, _1.title_en ] }
  end

  test "a client who books between the read and the save stops it, and nothing is saved" do
    empty = session
    rows = rows_for(@sara)
    book(empty)
    assert_raises(ProviderApp::DeleteAccountWriter::Changed) { save(rows) }
    assert_equal [ "active", "open" ], [ @sara.reload.status, empty.reload.status ]
  end

  test "someone else who changed the person meanwhile stops it too" do
    rows = rows_for(@sara)
    @sara.update_columns(name: "Sara M")
    assert_raises(ProviderApp::DeleteAccountWriter::Changed) { save(rows) }
    assert_equal "active", @sara.reload.status
  end

  test "the same number of statements for 1 session as for 100" do
    other = give_sports(Provider.create!(name: "Twin", kind: "academy", status: "approved"), "swimming")
    session
    one = trips { save(rows_for(@owner)) }.size
    @provider, @catalog = other, nil
    @main = Branch.create!(provider: other, name: "Main", status: "active", session_minutes: 60)
    @owner = give_sports(member("Owner 2", is_owner: true, coaches: true), "swimming")
    100.times { |i| session(coach: @owner, at: (i + 3).days.from_now) }
    assert_equal one, trips { save(rows_for(@owner)) }.size
  end

  test "a private coach's clients are told without the coach's name, and their waiting requests are withdrawn" do
    make_place(kind: "trainer")
    @provider.update!(name: "Lina Hassan")
    package
    slot = session(coach: nil, at: 2.days.ago).tap { book(_1) }
    request = SessionReplacementRequest.create!(booking: Booking.find_by(slot_id: slot.id), provider_id: @provider.id, client_id: @client.id,
                                                requested_by_type: "client", requested_by_id: @client.id, starts_at: 3.days.from_now,
                                                ends_at: 3.days.from_now + 1.hour, status: "pending", cancel_kind: "client", early: false)
    save(rows_for(@owner))
    note = Notification.where(recipient_id: @client.id).sole
    assert_not_includes [ note.title, note.body, note.title_en, note.body_en ].join(" "), "Lina"
    assert_equal "Your package with your private coach has ended", note.title_en
    assert_equal "withdrawn", request.reload.status
  end

  test "the same number of statements for 1 booked session as for 30" do
    counts = [ 1, 30 ].map do |booked|
      @catalog = nil
      make_place
      booked.times do |i|
        @client = Client.create!(phone: phone, password_hash: HASH, full_name: "C#{i}", email: "c#{booked}-#{i}@example.com")
        sub = package(used: 8)
        book(session(at: (i + 2).days.from_now)).update_columns(subscription_id: sub.id)
      end
      trips { save(rows_for(@owner)) }.size
    end
    assert_equal counts.first, counts.last
  end

  test "the same phone can sign up again" do
    phone = @sara.phone
    save(rows_for(@sara))
    assert GymUser.create!(provider: @provider, name: "New", phone: phone, status: "active")
  end

  test "files go after the save, and one that fails doesn't undo it" do
    sport_file(@sara)
    gone = []
    keys = @sara.sport_document_files.pluck(:file_key)
    swap_method(Storage.current, :delete, ->(key) { gone << key; raise "disk" }) { save(rows_for(@sara)) }
    assert_equal keys.sort, gone.sort
    assert_not SportDocumentFile.exists?(gym_user_id: @sara.id)
    assert_equal "removed", @sara.reload.status
  end

  # Many other places, their coaches, branches and sessions, all booked by one client of their own.
  def crowd!
    other = Client.create!(phone: phone, password_hash: HASH, full_name: "Crowd")
    Crowd.add(other, Subscription.create!(client: other, partner_type: "training", provider_id: @provider.id, status: "active", price_piastres: 1,
                                          commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 90.days.from_now))
  end

  # A padel package only Sara teaches: when she leaves, it follows the one sport still taught, swimming.
  def padel_package
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    ProviderPackage.create!(provider: @provider, name: "Padel 8", duration_days: 30, price_piastres: 80_000, session_count: 8, sport_id: sport_id("padel"))
  end

  test "a coach leaving reads no whole table of coaches or packages" do
    package = padel_package
    crowd!
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO provider_packages (provider_id, name, duration_days, price_piastres, session_count, booking_type, created_at, updated_at)
        SELECT p.id, 'Other ' || n, 30, 100, 8, 'group', now(), now() FROM providers p, generate_series(1, 2) n WHERE p.name LIKE 'Place %';
      ANALYZE provider_packages;
    SQL
    rows = rows_for(@sara)
    scans = full_scans { save(rows) }
    assert_empty scans & %w[gym_users provider_packages]
    assert_equal [ "removed", sport_id("swimming") ], [ @sara.reload.status, package.reload.sport_id ]
  end

  test "a package changed since it was read stops it" do
    package = padel_package
    rows = rows_for(@sara)
    package.update_columns(name: "Padel eight")
    assert_raises(ProviderApp::DeleteAccountWriter::Changed) { save(rows) }
    assert_equal [ "active", sport_id("padel") ], [ @sara.reload.status, package.reload.sport_id ]
  end
end
