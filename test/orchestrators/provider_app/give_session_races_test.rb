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
    [ Booking, SessionSlot, GymUser, Branch ].each { _1.where(provider_id: @academy.id).delete_all }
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
end
