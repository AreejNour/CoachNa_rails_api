require "test_helper"
require "support/delete_account"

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
    card(@sara)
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
    assert_equal 0, CoachCard.where(gym_user_id: [ @owner.id, @sara.id, @omar.id ]).count + Document.where(provider_id: @provider.id).count
    assert_equal "deleted", ProviderStatusChange.where(provider_id: @provider.id).sole.to_status
    note = Notification.where(recipient_type: "client", recipient_id: @client.id).sole
    assert_equal [ "provider_closed", "Your package with Place has ended" ], [ note.type, note.title_en ]
    assert_equal note.id, OutboxMessage.where(kind: "push").sole.payload["notificationId"]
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
    other = Provider.create!(name: "Twin", kind: "academy", status: "approved", sports: %w[swimming])
    session
    one = trips { save(rows_for(@owner)) }.size
    @provider, @catalog = other, nil
    @main = Branch.create!(provider: other, name: "Main", status: "active", session_minutes: 60)
    @owner = member("Owner 2", is_owner: true, coaches: true)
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

  test "the same phone can sign up again" do
    phone = @sara.phone
    save(rows_for(@sara))
    assert GymUser.create!(provider: @provider, name: "New", phone: phone, status: "active")
  end

  test "files go after the save, and one that fails doesn't undo it" do
    card(@sara)
    gone = []
    keys = @sara.coach_cards.pluck(:image_key)
    swap_method(Storage.current, :delete, ->(key) { gone << key; raise "disk" }) { save(rows_for(@sara)) }
    assert_equal keys.sort, gone.sort
    assert_not CoachCard.exists?(gym_user_id: @sara.id)
    assert_equal "removed", @sara.reload.status
  end
end
