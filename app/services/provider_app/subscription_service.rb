module ProviderApp
  # What clients bought, when their session moves: those who can't come get it back, and one bought on its own follows its session.
  class SubscriptionService
    EXTRA_DAYS = 7.days # a package that gets a session back lasts at least this much longer

    # `people`: with what each booked one got back. `subscriptions`: the changed ones. `payments`: those to refund, flagged for the
    # admin; no money moves here.
    Settled = Data.define(:people, :subscriptions, :payments)

    # `change`: a SessionChangeDto.
    def initialize(change) = @change = change

    # `people`: from SessionService.who_comes, in order: several may have booked with one package.
    def follow_move(people)
      return Settled.new(people: people, subscriptions: [], payments: []) if @change.gym?

      @before = people.filter_map { _1.place.subscription }.index_by(&:id)
      @now = @before.dup
      @payments = []
      people = people.map { _1.moved? || _1.paying? ? _1 : _1.with(outcome: give_back(_1.place)) }
      people.each { extend_single(_1.place.subscription&.id) if _1.moved? }
      Settled.new(people: people, subscriptions: @now.values.reject { _1 == @before[_1.id] }, payments: @payments)
    end

    private

    # nil when there is nothing to give back.
    def give_back(place)
      bought = @now[place.subscription&.id]
      return unless bought

      bought.provider_package_id ? return_session(bought) : refund(place.payment)
    end

    def return_session(bought)
      ended = bought.status == "ended" && bought.partner_type == "training"
      used = [ bought.sessions_used.to_i - 1, 0 ].max
      @now[bought.id] = bought.with(sessions_used: used, ends_at: [ bought.ends_at, @change.now + EXTRA_DAYS ].max, status: ended ? "active" : bought.status)
      { type: "package", left: bought.sessions_total.to_i - used, total: bought.sessions_total.to_i }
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
