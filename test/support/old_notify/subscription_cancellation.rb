# TEMPORARY (notification service, Task 12b; remove in Task 15): today's code, copied before the switch to Notify,
# so the old-vs-new comparison (test/notify/session_staff_compare_test.rb) can run the old way.
# Unchanged except the namespace: Admin::OldNotify.
module Admin
  module OldNotify
    # Ends a coach subscription now on the admin's say-so: status `cancelled`, so access and the chat
    # (open only while `active`) stop. A subscription that is no longer current (ended, cancelled,
    # payment failed, checkout never paid) is left as it is, except training that ran out with sessions still booked
    # ahead (a session moved past the end): those are freed like any other. A training package's or single session's
    # upcoming bookings are cancelled too, so the seats are free for other clients, and their coaches (and the
    # owner) are told. The client hears from whoever ends it (Admin::PaymentRefund).
    module SubscriptionCancellation
      # Mirrors coaches_api CURRENT_STATUSES (src/db/schema/subscriptions.ts).
      CURRENT_STATUSES = %w[pending_payment awaiting_questionnaire awaiting_plan active].freeze

      # When this call cancelled it: how many upcoming sessions went with it (0 or more, so truthy). False
      # when there was nothing to cancel. Locks the row so a concurrent change can't be overwritten.
      def self.cancel!(subscription)
        return false unless subscription

        subscription.transaction do
          # Seats first, subscription last: the lock order the Node API's payments use.
          seats = subscription.partner_type == "training" ? lock_upcoming(subscription) : []
          subscription.lock!
          next false unless CURRENT_STATUSES.include?(subscription.status) || (subscription.status == "ended" && seats.any?)

          free(seats)
          tell_staff!(subscription, seats)
          subscription.update!(status: "cancelled")
          seats.size
        end
      end

      # Whether `cancel!` has something to do: what the refund form offers.
      def self.endable?(subscription)
        CURRENT_STATUSES.include?(subscription.status) || (subscription.status == "ended" && upcoming_count(subscription).positive?)
      end

      # How many sessions would go with it.
      def self.upcoming_count(subscription)
        return 0 unless subscription.partner_type == "training"

        SessionSlot.open.where(id: booked(subscription).select(:slot_id)).where("starts_at > ?", Time.current).count
      end

      def self.booked(subscription) = Booking.where(subscription_id: subscription.id, status: "booked")

      # The upcoming paid bookings, with their sessions locked, then the bookings, in id order. A seat still
      # waiting for its payment is left to the Node API, which asks Paymob before it lets go.
      def self.lock_upcoming(subscription)
        taken = booked(subscription)
        slots = SessionSlot.open.where(id: taken.select(:slot_id)).where("starts_at > ?", Time.current).order(:id).lock.to_a.index_by(&:id)
        taken.where(slot_id: slots.keys).order(:id).lock.map { |b| [ b, slots[b.slot_id] ] }
      end

      def self.free(seats)
        now = Time.current
        seats.each do |booking, slot|
          booking.update!(status: "cancelled", cancelled_by: "staff", cancelled_at: now)
          slot.update!(booked_count: [ slot.booked_count - 1, 0 ].max)
        end
      end

      # One push each: the owner about all of them, a coach about their own.
      def self.tell_staff!(subscription, seats)
        return if seats.empty?

        provider = Provider.find(subscription.provider_id)
        slots = seats.map(&:last).sort_by(&:starts_at)
        owner = provider.gym_users.find_by(is_owner: true)
        told = slots.group_by { ProviderApp::SessionCoachPush.coach_of(_1, provider) }
        told[owner] = slots
        name = subscription.child&.first_name || subscription.client.full_name
        told.each do |user, theirs|
          next if user.nil? || user.status == "removed"

          CoachApp::Outbox.push!(
            payload: { recipient: { type: "provider", id: user.id }, title: { ar: title_ar(name, theirs.size), en: title_en(name, theirs.size) },
                       body: { ar: body(theirs, :ar), en: body(theirs, :en) }, data: { screen: "provider_sessions", slotId: theirs.first.id } },
            type: "session_client_removed"
          )
        end
      end

      def self.title_en(name, count)
        count == 1 ? "#{name}'s session is off" : "#{name}'s #{count} upcoming sessions are off"
      end

      def self.title_ar(name, count)
        case count
        when 1 then "أُلغيت حصة #{name}"
        when 2 then "أُلغيت حصتا #{name} القادمتان"
        else "أُلغيت حصص #{name} القادمة: #{count.to_s.gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }}"
        end
      end

      def self.body(slots, language)
        line = ProviderApp::SessionCoachPush.line(slots.first, language)
        first = { ar: "أولها: ", en: "First: " }[language] if slots.many?
        why = { ar: "أنهى فريق تمارينو اشتراك العميل، ومكانه متاح الآن.", en: "Tamareeno ended the client's purchase. Their place is free now." }[language]
        "#{first}#{line}. #{why}"
      end
      private_class_method :booked, :lock_upcoming, :free, :tell_staff!, :title_en, :title_ar, :body
    end
  end
end
