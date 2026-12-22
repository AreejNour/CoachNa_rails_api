require "test_helper"
require "support/session_races"
require "support/finish_session"

class ProviderApp::FinishSessionRacesTest < ActiveSupport::TestCase
  include SessionRaces
  include FinishSession

  setup { @slot.update!(starts_at: 1.hour.ago, ends_at: Time.current) }

  def finishing(by)
    academy = Provider.find(@academy.id)
    -> { finish_session(academy, @slot, by: by).notified }
  end

  # How many saves found the session changed since they read it.
  def saves_again
    again = 0
    real = ProviderApp::FinishSessionWriter.method(:save!)
    save = lambda do |rows|
      real.call(rows)
    rescue ProviderApp::FinishSessionWriter::Changed
      again += 1
      raise
    end
    swap_method(ProviderApp::FinishSessionWriter, :save!, save) { yield }
    again
  end

  test "the coach and the owner finish it at the same moment: finished once, every client asked once, both answers 200" do
    places = Array.new(3) { seat }
    again = saves_again do
      ROUNDS.times do
        SessionSlot.where(id: @slot.id).update_all(finished_at: nil, finished_by: nil)
        Booking.where(slot_id: @slot.id).update_all(rate_asked_at: nil)
        Notification.where(type: "session_finished").delete_all
        OutboxMessage.delete_all
        told = together(finishing(@sara), finishing(@owner))
        assert_equal [ 0, 3 ], told.sort, "one of them asks, the other finds it finished"
        assert_equal places.map(&:client_id).sort, Notification.where(type: "session_finished").pluck(:recipient_id).sort
        assert_equal 3, OutboxMessage.count
      end
    end
    assert_operator again, :>, 0, "they never really met"
  end
end
