require "support/give_session"

# Several people changing one session at the same moment, on real connections: nothing is rolled back, so it deletes its own rows.
module SessionRaces
  extend ActiveSupport::Concern
  include GiveSession

  ROUNDS = 30

  included do
    self.use_transactional_tests = false
    setup { make_given }
    teardown { delete_everything }
  end

  def delete_everything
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

  def moving(slot, at)
    academy = Provider.find(@academy.id)
    -> { move_session(academy, slot, by: @owner, at: at) && :moved }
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
          session = SessionSlot.lock.find(@slot.id)
          booking = Booking.lock.find(place.id)
          booking.status == from && session.status == "open" ? yield(booking) : :too_late
        end
      rescue ActiveRecord::Deadlocked
        raise if again

        again = true
        retry
      end
    end
  end

  def back_where_it_was(was) = SessionSlot.where(id: @slot.id).update_all(starts_at: was, ends_at: was + 1.hour, booked_count: 0)

  # How many saves found something changed since they read.
  def saves_again
    again = 0
    real = ProviderApp::SessionChangeWriter.method(:save!)
    save = lambda do |rows|
      real.call(rows)
    rescue ProviderApp::SessionChangeWriter::Changed, ActiveRecord::Deadlocked
      again += 1
      raise
    end
    swap_method(ProviderApp::SessionChangeWriter, :save!, save) { yield }
    again
  end
end
