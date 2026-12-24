require "test_helper"
require "support/give_session"

# SessionService.give, SessionNoticeService and SessionChangeMapper: what is decided, without the database.
class ProviderApp::GiveSessionDecisionsTest < ActiveSupport::TestCase
  include GiveSession

  setup do
    freeze_time
    make_given
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def decide(by: @owner, note: nil, **)
    loaded = change(**)
    assert_no_trips do
      given = ProviderApp::SessionService.give(loaded, by: by, note: note)
      notices = ProviderApp::SessionNoticeService.new(loaded, by: by).given(note: note)
      [ given, notices, ProviderApp::SessionChangeMapper.call(loaded, given, notices) ]
    end
  end

  def told(**) = decide(**)[1].map { [ _1[:type], _1.dig(:to, :id) ] }

  test "its new values" do
    values = decide(note: "ill").first.values
    assert_equal({ coach_id: @omar.id, coach_changed_at: Time.current, coach_changed_from_name: "Sara", coach_change_note: "ill", coach_changed_by: @owner.id,
                   coach_changed_by_admin: false, closed_at: nil }, values)
    assert_equal @owner.id, decide(to: @owner).first.values[:coach_id], "the owner's own carry the owner's id at an academy (A4)"
    assert_equal [ @admin.id, true ], decide(by: @admin).first.values.values_at(:coach_changed_by, :coach_changed_by_admin)
  end

  test "a closed session goes back on sale, unless the place no longer offers its type" do
    @slot.update!(closed_at: 1.hour.ago)
    assert_nil decide.first.values[:closed_at]
    @academy.update!(audiences: %w[women])
    assert_equal @slot.closed_at, decide.first.values[:closed_at]
  end

  test "only the empty private times under its hour go" do
    empty = session(coach: @omar, at: @slot.starts_at + 30.minutes)
    session(coach: @omar, at: @slot.ends_at)
    assert_equal [ empty.id ], decide.first.cancelled.map(&:id)
    assert_equal [ empty.id ], decide.last.others.pluck(:id)
  end

  test "who hears: both coaches, never the one who did it; the owner when CoachNa did" do
    assert_equal [ [ "session.assigned.staff", @omar.id ], [ "session.unassigned.staff", @sara.id ] ], told
    assert_equal [ [ "session.unassigned.staff", @sara.id ] ], told(to: @owner)
    assert_equal [ [ "session.assigned.staff", @omar.id ], [ "session.unassigned.staff", @sara.id ], [ "session.coach_changed.staff_by_admin", @owner.id ] ], told(by: @admin)
    assert_equal [ [ "session.assigned.staff", @owner.id ], [ "session.unassigned.staff", @sara.id ] ], told(by: @admin, to: @owner)
    @sara.update!(status: "removed")
    assert_equal [ [ "session.assigned.staff", @omar.id ] ], told
  end

  test "a client with two places is told once, about their first booked one" do
    first = seat(created_at: 3.hours.ago, status: "pending_payment")
    kid = ClientChild.create!(client_id: first.client_id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
    first.update!(child: kid)
    booked = Booking.create!(client: first.client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked", created_at: 1.hour.ago)
    notices = decide[1].select { _1.dig(:to, :type) == "client" }
    assert_equal [ booked.id ], notices.map { _1.dig(:refs, :bookingId) }
  end

  # The words are Node's (src/notify/catalog/sessions.ts); the requests carry ids and what the message states (D9).
  test "each notice is one notify row, in order, with the facts Node words it from" do
    client = seat.client
    rows = decide(note: "ill").last
    assert_empty rows.notifications
    assert_equal %w[notify notify notify], rows.messages.pluck(:kind)
    assert_equal rows.messages.pluck(:created_at), rows.messages.pluck(:created_at).uniq.sort
    to_client, to_omar, to_sara = rows.messages.pluck(:payload)
    assert_equal({ "v" => 1, "type" => "session.coach_changed.client", "channels" => %w[in_app push email],
                   "to" => { "type" => "client", "id" => client.id }, "refs" => { "slotId" => @slot.id, "bookingId" => Booking.find_by!(client_id: client.id, slot_id: @slot.id).id },
                   "facts" => { "startsAt" => @slot.starts_at.utc.iso8601(3), "branchId" => @slot.branch_id, "coachId" => @omar.id, "newCoachId" => @omar.id,
                                "oldCoachName" => "Sara", "note" => "ill" } }, to_client)
    assert_equal [ "session.assigned.staff", { "type" => "provider", "id" => @omar.id }, { "slotId" => @slot.id },
                   { "startsAt" => @slot.starts_at.utc.iso8601(3), "branchId" => @slot.branch_id, "coachId" => @omar.id } ],
                 to_omar.values_at("type", "to", "refs", "facts")
    assert_equal({ "startsAt" => @slot.starts_at.utc.iso8601(3), "branchId" => @slot.branch_id, "coachId" => @sara.id, "newCoachId" => @omar.id }, to_sara["facts"])
    # Given to the owner: the WhatsApp check has no coach; their name is still read by id.
    owner_facts = decide(to: @owner).last.messages.first[:payload]["facts"]
    assert_equal [ nil, @owner.id ], owner_facts.values_at("coachId", "newCoachId")
  end
end
