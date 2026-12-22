require "test_helper"
require "support/finish_session"

class ProviderApp::FinishSessionOrchestratorTest < ActiveSupport::TestCase
  include FinishSession

  Writer = ProviderApp::FinishSessionWriter

  setup do
    freeze_time
    make_started
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  test "as many trips for 30 clients as for 1, 12 at most" do
    seat
    one = trips { assert_equal 1, finish.notified }
    Booking.where(slot_id: @slot.id).delete_all
    Notification.delete_all
    @slot.reload.update!(finished_at: nil, finished_by: nil, booked_count: 0)
    30.times { seat }
    thirty = trips { assert_equal 30, finish.notified }
    assert_equal one.size, thirty.size
    assert_operator one.size, :<=, 12
    puts "finish a session: #{one.size} trips" if ENV["SHOW"]
  end

  test "the layers that decide send no query" do
    seat
    context = ProviderApp::FinishSessionContext.load(provider_id: @academy.id, session_id: @slot.id)
    assert_no_trips do
      input = ProviderApp::FinishSessionInputValidator.call!(session_id: @slot.id)
      finish = ProviderApp::FinishSessionDto.new(context, provider: @academy, by: @sara, now: Time.current)
      ProviderApp::FinishSessionRulesValidator.call!(finish)
      planned = ProviderApp::SessionFinishService.new(finish).plan
      ProviderApp::FinishSessionMapper.call(finish, planned)
      assert_equal input.session_id, finish.session.id
    end
  end

  test "its coach finishes it: stamped, every booked client asked once, a parent with a child once" do
    place = seat
    with_child(place)
    away = seat(coming: "no")
    seat(status: "cancelled")
    result = finish
    assert_equal [ Time.current, "coach" ], @slot.reload.then { [ _1.finished_at, _1.finished_by ] }
    assert_equal 1, result.notified
    assert_equal [ place.client_id ], asked.pluck(:recipient_id)
    note = asked.first
    assert_equal [ "How was your session?", "Your session with Sara is finished. Did you attend? Tell us how it went.", { "screen" => "training_bookings", "bookingId" => place.id } ],
                 [ note.title_en, note.body_en, note.data ]
    assert_equal [ "كيف كانت حصتك؟", "انتهت حصتك مع Sara. هل حضرت؟ أخبرنا كيف كانت." ], [ note.title, note.body ]
    assert_equal [ "push" ], OutboxMessage.pluck(:kind)
    assert_equal note.id, OutboxMessage.first.payload["notificationId"]
    assert Booking.where(slot_id: @slot.id, status: "booked").all? { _1.rate_asked_at == Time.current }
    assert_nil Notification.find_by(recipient_id: away.client_id)
    assert_equal({ finished: true, finishedAt: Time.current.iso8601, finishedBy: "coach" },
                 ProviderApp::FinishSessionResponseDto.new(result).as_json[:session].slice(:finished, :finishedAt, :finishedBy))
  end

  test "the owner finishes a coach's session, and their own; CoachNa's team any" do
    finish(by: @owner)
    assert_equal "owner", @slot.reload.finished_by
    own = session(coach: nil, at: 2.hours.ago)
    finish(by: @owner, slot: own)
    assert_equal "coach", own.reload.finished_by
    other = session(coach: @omar, at: 2.hours.ago)
    finish(by: @admin, slot: other)
    assert_equal "admin", other.reload.finished_by
  end

  test "another coach may not; not before it starts; not a cancelled one; not another place's" do
    assert_refused(403, "forbidden") { finish(by: @omar) }
    ahead = session(coach: @sara, at: 1.minute.from_now)
    assert_refused(409, "session not started") { finish(slot: ahead) }
    gone = session(coach: @sara, at: 2.hours.ago, status: "cancelled")
    assert_refused(409, "session not open") { finish(slot: gone) }
    elsewhere = Provider.create!(name: "Elsewhere", kind: "trainer", status: "approved")
    assert_refused(404, "not found") { finish_session(elsewhere, @slot, by: @owner) }
    assert_refused(404, "not found") { ProviderApp::FinishSessionInputValidator.call!(session_id: "nope") }
    assert_nil @slot.reload.finished_at
  end

  test "finished already: the session as it is, and nobody is asked again" do
    seat
    finish
    travel 1.minute
    result = finish(by: @owner)
    assert_equal [ 0, 1, "coach" ], [ result.notified, asked.count, @slot.reload.finished_by ]
  end

  test "a coach who deleted their account: finished, nobody asked about them" do
    seat
    @sara.update_columns(deleted_at: Time.current)
    finish(by: @owner)
    assert_equal [ "owner", 0 ], [ @slot.reload.finished_by, asked.count ]
  end

  # Runs `meanwhile` between the read and the write, in a transaction of its own, the first time. Returns how many times it wrote.
  def interrupted(meanwhile)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, ->(rows) { (count += 1) == 1 && ActiveRecord::Base.transaction(requires_new: true) { meanwhile.call }; real.call(rows) }) { yield }
    count
  end

  test "a client books meanwhile: read again, and they are asked too" do
    seat
    late = nil
    assert_equal 2, interrupted(-> { late = seat }) { assert_equal 2, finish.notified }
    assert_includes asked.pluck(:recipient_id), late.client_id
  end

  test "someone else finishes it meanwhile: 200, asked once" do
    seat
    other = -> { SessionSlot.where(id: @slot.id).update_all(finished_at: Time.current, finished_by: "owner") }
    result = nil
    assert_equal 1, interrupted(other) { result = finish }
    assert_equal [ 0, 0, "owner" ], [ result.notified, asked.count, @slot.reload.finished_by ]
  end

  test "it keeps changing: 409 after three reads" do
    always = ->(_rows) { raise Writer::Changed }
    swap_method(Writer, :save!, always) { assert_refused(409, "session changed") { finish } }
  end

  # `sports` (11 rows) is read whole on purpose by the session list (approved 2026-12-21).
  test "reads no whole table" do
    make_others
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO outbox_messages (kind, payload, published_at) SELECT 'push', '{}', now() FROM generate_series(1, 20000);
      ANALYZE outbox_messages;
    SQL
    seat
    assert_empty full_scans { finish } - %w[sports]
  end
end
