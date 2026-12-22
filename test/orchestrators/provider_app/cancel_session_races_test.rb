require "test_helper"
require "support/session_races"

class ProviderApp::CancelSessionRacesTest < ActiveSupport::TestCase
  include SessionRaces

  setup { @was = @slot.starts_at }

  def cancelling(leaving: true)
    academy = Provider.find(@academy.id)
    -> { cancel_session(academy, @slot, by: @owner, leaving: leaving) && :cancelled }
  end

  def open_again
    back_where_it_was(@was)
    SessionSlot.where(id: @slot.id).update_all(status: "open", cancelled_at: nil)
  end

  # Notification requests to that client (`notify` rows; Node writes the in-app row).
  def told(place) = OutboxMessage.where(kind: "notify").count { _1.payload.dig("to", "id") == place.client_id }

  test "a client cancels at the same moment: the session goes back once" do
    done = []
    again = saves_again do
      ROUNDS.times do |i|
        open_again
        place = buyer(used: 3)
        client = client_does(place, i % 10 * 0.003, from: "booked") do |booking|
          booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
          SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count - 1")
          Subscription.where(id: booking.subscription_id).update_all("sessions_used = sessions_used - 1")
          :left
        end
        staff, client = together(cancelling, client)
        assert_equal [ :cancelled, 2, client == :left ? 0 : 1 ], [ staff, Subscription.find(place.subscription_id).sessions_used, told(place) ]
        done << client
      end
    end
    assert_equal %i[left too_late], done.uniq.sort, "one of them always came first"
    assert_operator again, :>, 0, "they never really met"
  end

  test "a payment lands at the same moment: told and given back, or never in it" do
    done = []
    again = saves_again do
      ROUNDS.times do |i|
        open_again
        place = buyer(used: 3, status: "pending_payment", paid: true)
        pay = client_does(place, i % 10 * 0.003, from: "pending_payment", payment_first: true) do |booking|
          booking.update!(status: "booked")
          :paid
        end
        staff, client = together(cancelling, pay)
        assert_equal [ :cancelled, *(client == :paid ? [ 2, 1 ] : [ 3, 0 ]) ], [ staff, Subscription.find(place.subscription_id).sessions_used, told(place) ]
        done << client
      end
    end
    assert_equal %i[paid too_late], done.uniq.sort, "one of them always came first"
    assert_operator again, :>, 0, "they never really met"
  end

  test "a session bought alone, cancelled by its client or paid for at the same moment: one refund check, and no error" do
    done = []
    again = saves_again do
      ROUNDS.times do |i|
        open_again
        paying = i.odd?
        place = buyer(single: true, status: paying ? "pending_payment" : "booked")
        paid = Payment.find_by!(subscription_id: place.subscription_id)
        # From 12 ms before the cancel to 15 ms after it, the same for both kinds of round.
        after = (i / 2 % 10 - 4) * 0.003
        cancel = cancelling
        client = client_does(place, [ after, 0 ].max, from: place.status, payment_first: paying) do |booking|
          if paying
            booking.update!(status: "booked")
            next :paid
          end
          booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
          SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count - 1")
          Subscription.lock.find(booking.subscription_id)
          Payment.where(id: paid.id, refund_needed_at: nil).update_all(refund_needed_at: Time.current)
          :left
        end
        staff, client = together(-> { sleep([ -after, 0 ].max) && cancel.call }, client)
        assert_equal :cancelled, staff
        # Someone whose payment lands after the cancel is settled by the Node API; everyone else has their refund check.
        assert_equal paying && client == :too_late, paid.reload.refund_needed_at.nil?
        told_by_staff = client == :paid || (!paying && client == :too_late)
        assert_equal told_by_staff ? 1 : 0, told(place)
        done << client
      end
    end
    assert_equal %i[left paid too_late], done.uniq.sort, "one of them always came first"
    assert_operator again, :>, 0, "they never really met"
  end

  test "a client books an empty session at the same moment: one of the two gets it" do
    done = []
    again = saves_again do
      ROUNDS.times do |i|
        Booking.where(slot_id: @slot.id).delete_all
        open_again
        client = Client.create!(phone: format("+2010998%05d", i), password_hash: "x", full_name: "Nour")
        book = lambda do
          sleep(i % 10 * 0.003)
          Booking.transaction do
            next :too_late if SessionSlot.lock.find(@slot.id).status != "open"

            Booking.create!(client: client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked")
            SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1")
            :booked
          end
        end
        done << together(cancelling(leaving: false), book)
      end
    end
    assert_equal [ [ :cancelled, :too_late ], [ "new time required", :booked ] ].to_set, done.to_set
    assert_operator again, :>, 0, "they never really met"
  end

  test "moved, or cancelled by someone else, at the same moment: no error but the one they should get" do
    done = []
    again = saves_again do
      ROUNDS.times do |i|
        open_again
        place = buyer(used: 3)
        done << together(cancelling, i.even? ? cancelling : moving(@slot, 9.days.from_now.change(usec: 0)))
        assert_equal [ "cancelled", 2 ], [ @slot.reload.status, Subscription.find(place.subscription_id).sessions_used ]
      end
    end
    assert_empty done.uniq - [ [ :cancelled, "session not open" ], [ "session not open", :cancelled ], [ :cancelled, :moved ] ]
    assert_operator again, :>, 0, "they never really met"
  end
end
