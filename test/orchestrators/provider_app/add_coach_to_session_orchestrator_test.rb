require "test_helper"
require "support/trips"

# A4 Task 8: a new coach added from a session and put on it, in one transaction.
class ProviderApp::AddCoachToSessionOrchestratorTest < ActiveSupport::TestCase
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  Writer = ProviderApp::SessionChangeWriter

  setup do
    freeze_time
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", schedule_by: "branch"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Maadi", status: "active")
    Branch.create!(provider: @academy, name: "Zamalek", status: "active")
    @owner = give_sports(GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH, is_owner: true, status: "active", coaches: true), "swimming")
    at = 3.days.from_now
    @slot = SessionSlot.create!(provider: @academy, branch: @branch, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 30, sport_id: sport_id("swimming"))
    @seq = 0
  end

  def seat
    @seq += 1
    client = Client.create!(phone: format("+2010777%05d", @seq), password_hash: HASH, full_name: "Client #{@seq}")
    Booking.create!(client: client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    @slot.update_columns(booked_count: @seq)
  end

  def add(phone: "01011112222")
    input = ProviderApp::NewCoachInputValidator.call!(session_id: @slot.id, params: { name: "Mona", gender: "female", phone: phone, country: "EG" })
    ProviderApp::AddCoachToSessionOrchestrator.call(provider: @academy, by: @owner, input: input)
  end

  test "the coach is added with the session's sport and branch and put on it" do
    seat
    result = add
    mona = result.coach
    assert_equal [ mona.id, mona.id ], [ @slot.reload.coach_id, result.session.coach_id ]
    assert_equal [ sport_id("swimming") ], mona.reload.sport_ids
    assert_equal [ @branch.id ], CoachBranch.where(gym_user_id: mona.id).pluck(:branch_id)
    assert_equal 1, result.notified
  end

  test "something changed before the save: everything is undone, the coach too, and it starts again: one coach" do
    seat
    count = 0
    real = Writer.method(:save!)
    swap_method(Writer, :save!, ->(rows) { (count += 1) == 1 ? raise(Writer::Changed) : real.call(rows) }) do
      assert_difference -> { GymUser.count }, 1 do
        add
      end
    end
    assert_equal 2, count
    assert_equal GymUser.find_by!(name: "Mona").id, @slot.reload.coach_id
    assert_equal 0, OutboxMessage.where(kind: "notify").count { _1.payload["type"] == "invite.coach" }
  end

  test "changed every time: 409 and nobody added" do
    seat
    swap_method(Writer, :save!, ->(_) { raise Writer::Changed }) do
      assert_no_difference -> { GymUser.count + OutboxMessage.count } do
        error = assert_raises(ApiError) { add }
        assert_equal [ 409, "session not open" ], [ error.status, error.message ]
      end
    end
  end

  test "as many statements for one client as for twenty" do
    seat
    one = trips { add }.size
    SessionSlot.where(id: @slot.id).update_all(coach_id: nil)
    19.times { seat }
    assert_equal one, trips { assert_equal 20, add(phone: "01011113333").notified }.size
  end
end
