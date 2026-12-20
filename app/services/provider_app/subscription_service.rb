module ProviderApp
  # What clients bought, when their session moves or is cancelled: those who lose it get it back, and one bought on its own follows
  # its session to a new time.
  class SubscriptionService
    EXTRA_DAYS = 7.days # a package that gets a session back lasts at least this much longer
    OVER = %w[ended cancelled payment_failed].freeze

    # `people`: with what each booked one got back. `subscriptions`: the changed ones. `payments`: those to refund, flagged for the
    # admin; no money moves here.
    Settled = Data.define(:people, :subscriptions, :payments)

    # `change`: a SessionChangeDto.
    def initialize(change) = @change = change

    # `people`: from SessionService.who_comes, in order: several may have booked with one package.
    def follow_move(people)
      return Settled.new(people: people, subscriptions: [], payments: []) if @change.gym?

      settle(people) do
        people = people.map { _1.moved? || _1.paying? ? _1 : _1.with(outcome: give_back(_1.place)) }
        people.each { extend_single(_1.place.subscription&.id) if _1.moved? }
      end
    end

    # The session is cancelled: everyone booked gets it back, in a gym too. Someone still paying isn't here: nothing was taken yet,
    # and a payment on its way is settled when it lands.
    def give_back_all
      people = @change.places.select { _1.booking.status == "booked" }.map { SessionService::Person.new(place: _1, why: "cancelled", outcome: nil) }
      settle(people) { people.map { _1.with(outcome: give_back(_1.place)) } }
    end

    private

    # The block returns the people with their outcomes, and leaves the rest in @now and @payments.
    def settle(people)
      @before = people.filter_map { _1.place.subscription }.index_by(&:id)
      @now = @before.dup
      @payments = []
      people = yield
      Settled.new(people: people, subscriptions: @now.values.reject { _1 == @before[_1.id] }, payments: @payments)
    end

    # nil when there is nothing to give back.
    def give_back(place)
      bought = @now[place.subscription&.id]
      return unless bought

      bought.provider_package_id ? return_session(bought) : refund(place.payment)
    end

    def return_session(bought)
      used = [ bought.sessions_used.to_i - 1, 0 ].max
      @now[bought.id] = bought.with(sessions_used: used, ends_at: [ bought.ends_at, @change.now + EXTRA_DAYS ].max, status: active_again?(bought) ? "active" : bought.status)
      { type: "package", left: bought.sessions_total.to_i - used, total: bought.sessions_total.to_i }
    end

    # A client may have several training packages, but only one current subscription of any other kind: that one stays over unless we
    # know there is no other.
    def active_again?(bought)
      return false if bought.status != "ended"

      bought.partner_type == "training" || (bought.other_current == false && @now.values.none? do |other|
        other.id != bought.id && other.client_id == bought.client_id && other.partner_type == bought.partner_type && OVER.exclude?(other.status)
      end)
    end

    # One check for each payment, however many places it paid for; none when some of it was given back already.
    def refund(payment)
      return if payment.nil? || payment.refunded || @payments.any? { _1.id == payment.id }

      @payments << payment
      { type: "refund", amount_piastres: payment.amount_piastres }
    end

    # Otherwise it would count as over while the client still has to come. Packages keep their own end.
    def extend_single(id)
      bought = @now[id]
      return unless bought && bought.partner_type == "training" && bought.provider_package_id.nil?

      @now[id] = bought.with(ends_at: @change.ends_at, status: bought.status == "ended" && @change.ends_at > @change.now ? "active" : bought.status)
    end
  end
end
