require "test_helper"
require "support/give_session"

# Several people at the same moment, on real connections: nothing here is rolled back, so it deletes its own rows.
class ProviderApp::GiveSessionRacesTest < ActiveSupport::TestCase
  include GiveSession

  self.use_transactional_tests = false
  ROUNDS = 30

  setup { make_given }

  teardown do
    clients = Booking.where(provider: @academy).pluck(:client_id)
    people = GymUser.where(provider: @academy).ids
    Notification.where(recipient_id: clients + people).delete_all
    OutboxMessage.delete_all
    PaymentRefund.delete_all
    Payment.delete_all
    elsewhere = Provider.where(name: "Elsewhere").ids
    [ Booking, SessionSlot, Branch ].each { _1.where(provider_id: elsewhere).delete_all }
    Provider.where(id: elsewhere).delete_all
    [ Booking, SessionSlot, GymUser, Branch, Subscription, ProviderPackage ].each { _1.where(provider_id: @academy.id).delete_all }
    Client.where(id: clients).or(Client.where("phone LIKE '+2010998%'")).delete_all
    @academy.delete
  end

  # All at once, each on its own connection. Returns what each gave, or the error's message.
  def together(*jobs)
    go = Queue.new
    threads = jobs.map do |job|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          go.pop
          job.call
        rescue ApiError => e
          e.message
        end
      end
    end
    jobs.size.times { go << true }
    threads.map { |thread| Timeout.timeout(20) { thread.value } }
  end

  def giving(slot)
    academy = Provider.find(@academy.id)
    input = ProviderApp::GiveSessionInputValidator.call!(session_id: slot.id, coach_id: @omar.id)
    -> { ProviderApp::GiveSessionOrchestrator.call(provider: academy, by: @owner, input: input) && :given }
  end

  test "two sessions at one hour to one coach: exactly one gets there" do
    other = session(coach: @owner, at: @slot.starts_at, kind: "group", sport: "football")
    tries = 0
    real = ProviderApp::SessionChangeWriter.method(:save!)
    swap_method(ProviderApp::SessionChangeWriter, :save!, ->(rows) { tries += 1; real.call(rows) }) do
      ROUNDS.times do
        SessionSlot.where(id: @slot.id).update_all(coach_id: @sara.id)
        SessionSlot.where(id: other.id).update_all(coach_id: @owner.id)
        assert_equal [ "coach busy", "given" ], together(giving(@slot), giving(other)).map(&:to_s).sort
        assert_equal 1, SessionSlot.where(id: [ @slot.id, other.id ], coach_id: @omar.id).count
      end
    end
    assert_operator tries, :>, ROUNDS, "they never really met"
  end

  test "a client books while it is given: booked, and told exactly once" do
    clients = Array.new(ROUNDS) { |i| Client.create!(phone: format("+2010998%05d", i), password_hash: "x", full_name: "Nour") }
    missed = again = 0
    real = ProviderApp::SessionChangeWriter.method(:save!)
    count = lambda do |rows|
      real.call(rows)
    rescue ProviderApp::SessionChangeWriter::Changed
      again += 1
      raise
    end
    clients.each_with_index do |client, i|
      SessionSlot.where(id: @slot.id).update_all(coach_id: @sara.id)
      Notification.where(recipient_id: client.id).delete_all
      before = nil
      booking = lambda do
        sleep(i % 10 * 0.002)
        Booking.transaction do
          before = SessionSlot.lock.find(@slot.id).coach_id
          Booking.create!(client: client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked")
          SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1")
        end
        :booked
      end
      result = swap_method(ProviderApp::SessionChangeWriter, :save!, count) { together(giving(@slot), booking) }
      assert_equal %i[given booked], result
      told = Notification.where(recipient_id: client.id).count
      in_time = before == @sara.id
      missed += 1 if told != (in_time ? 1 : 0) # booked with Omar already: nothing to tell
    end
    assert_equal 0, missed
    assert_operator again, :>, 0, "nobody ever booked between the read and the save"
    assert_equal ROUNDS, SessionSlot.find(@slot.id).booked_count
  end

  def somebody_waits?
    db = ActiveRecord::Base.lease_connection
    db.execute("SELECT pg_stat_clear_snapshot()") # a transaction sees the same activity until then
    db.select_value("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'").positive?
  end

  def wait_for_somebody = 500.times { somebody_waits? ? break : sleep(0.01) }

  test "the owner removes the new coach while the save waits for the session: not given to them" do
    giver = nil
    GymUser.transaction do # as AcademyCoaches.remove! does: it holds every coming session
      SessionSlot.where(provider: @academy).order(:id).lock.load
      job = giving(@slot)
      giver = Thread.new { ActiveRecord::Base.connection_pool.with_connection { job.call } rescue $!.message }
      wait_for_somebody
      assert somebody_waits?
      @omar.update!(status: "removed")
    end
    assert_equal "invalid coach", Timeout.timeout(20) { giver.value }
    assert_equal @sara.id, @slot.reload.coach_id
  end

  test "somebody else takes the same sessions in id order: nobody is thrown out" do
    ROUNDS.times do |i|
      SessionSlot.where(provider: @academy).where.not(id: @slot.id).delete_all
      SessionSlot.where(id: @slot.id).update_all(coach_id: @sara.id)
      session(coach: @omar, at: @slot.starts_at, kind: "private") # its id is sometimes before the given one's, sometimes after
      other = lambda do
        sleep(i % 10 * 0.002)
        SessionSlot.transaction { SessionSlot.where(provider: @academy).order(:id).ids.each { |id| SessionSlot.lock.find(id); sleep 0.002 } }
        :done
      end
      assert_equal %i[given done], together(giving(@slot), other)
    end
  end

  def moving(slot, at)
    academy = Provider.find(@academy.id)
    -> { move_session(academy, slot, by: @owner, at: at) && :moved }
  end

  test "two sessions moved to one hour of one coach: exactly one gets there" do
    other = session(coach: @sara, at: @slot.starts_at + 1.day, kind: "group", sport: "football")
    was = [ @slot, other ].to_h { [ _1.id, _1.starts_at ] }
    later = 9.days.from_now.change(usec: 0)
    tries = 0
    real = ProviderApp::SessionChangeWriter.method(:save!)
    swap_method(ProviderApp::SessionChangeWriter, :save!, ->(rows) { tries += 1; real.call(rows) }) do
      ROUNDS.times do
        was.each { |id, at| SessionSlot.where(id: id).update_all(starts_at: at, ends_at: at + 1.hour) }
        assert_equal [ "coach busy", "moved" ], together(moving(@slot, later), moving(other, later)).map(&:to_s).sort
      end
    end
    assert_operator tries, :>, ROUNDS, "they never really met"
  end

  # What the client app does to a place (coaches_api), in its own order, and once more when Postgres stops one of the two (retryOnce):
  # a cancel takes the session, the booking, the package and the payment; a payment that lands takes the payment first.
  def client_does(place, wait, from:, payment_first: false)
    lambda do
      sleep(wait)
      again = false
      begin
        Booking.transaction do
          Payment.where(subscription_id: place.subscription_id).lock.load if payment_first
          SessionSlot.lock.find(@slot.id)
          booking = Booking.lock.find(place.id)
          booking.status == from ? yield(booking) : :too_late
        end
      rescue ActiveRecord::Deadlocked
        raise if again

        again = true
        retry
      end
    end
  end

  def back_where_it_was(was) = SessionSlot.where(id: @slot.id).update_all(starts_at: was, ends_at: was + 1.hour, booked_count: 0)

  test "a client cancels while it moves: the session goes back once, and they hear one thing" do
    later, was = 9.days.from_now.change(usec: 0), @slot.starts_at
    done = Array.new(ROUNDS) do |i|
      back_where_it_was(was)
      place = buyer(ends_at: 5.days.from_now, used: 3) # can't come to the new time
      cancel = client_does(place, i % 10 * 0.003, from: "booked") do |booking|
        booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
        Subscription.where(id: booking.subscription_id).update_all("sessions_used = sessions_used - 1")
        SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count - 1")
        :cancelled
      end
      moved, client = together(moving(@slot, later), cancel)
      assert_equal :moved, moved
      assert_equal 2, Subscription.find(place.subscription_id).sessions_used
      assert_equal 0, SessionSlot.find(@slot.id).booked_count
      # Cancelled before it moved: nothing more to hear.
      assert_equal client == :cancelled ? [ "client", 0 ] : [ "staff", 1 ], [ place.reload.cancelled_by, Notification.where(recipient_id: place.client_id).count ]
      client
    end
    assert_equal %i[cancelled too_late], done.uniq.sort, "one of them always came first"
  end

  test "a client cancels a session bought alone while it moves: one refund, and nobody gets an error" do
    later, was = 9.days.from_now.change(usec: 0), @slot.starts_at
    done = Array.new(ROUNDS) do |i|
      back_where_it_was(was)
      place = buyer(single: true)
      busy_at(place, later)
      cancel = client_does(place, i % 10 * 0.003, from: "booked") do |booking|
        booking.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
        SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count - 1")
        Subscription.lock.find(booking.subscription_id)
        Payment.where(subscription_id: booking.subscription_id, refund_needed_at: nil).update_all(refund_needed_at: Time.current)
        :cancelled
      end
      moved, client = together(moving(@slot, later), cancel)
      assert_equal :moved, moved
      assert_includes %i[cancelled too_late], client
      assert Payment.find_by(subscription_id: place.subscription_id).refund_needed_at
      assert_equal 0, SessionSlot.find(@slot.id).booked_count
      client
    end
    assert_equal %i[cancelled too_late], done.uniq.sort, "one of them always came first"
  end

  test "a payment lands while it moves: the client gets the session back or their seat is gone, never both" do
    later, was = 9.days.from_now.change(usec: 0), @slot.starts_at
    done = Array.new(ROUNDS) do |i|
      back_where_it_was(was)
      place = buyer(ends_at: 5.days.from_now, used: 3, status: "pending_payment", paid: true)
      pay = client_does(place, i % 10 * 0.003, from: "pending_payment", payment_first: true) do |booking|
        booking.update!(status: "booked")
        Subscription.where(id: booking.subscription_id).update_all(status: "active")
        :paid
      end
      moved, client = together(moving(@slot, later), pay)
      assert_equal :moved, moved
      assert_equal client == :paid ? [ "staff", 2 ] : [ nil, 3 ], [ place.reload.cancelled_by, Subscription.find(place.subscription_id).sessions_used ]
      client
    end
    assert_equal %i[paid too_late], done.uniq.sort, "one of them always came first"
  end
end
