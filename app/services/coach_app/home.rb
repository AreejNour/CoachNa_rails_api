module CoachApp
  # The coach app's home dashboard in one response. Counts and money come from the same queries as
  # the Clients, Messages and Earnings screens, so the numbers match what those screens show.
  module Home
    WINDOW = 30.days
    ENDING_SOON = 7.days
    NEW_CLIENTS_SHOWN = 3
    APP_STATUSES = { "awaiting_questionnaire" => "answering", "awaiting_plan" => "needs_plan",
                     "active" => "active" }.freeze

    def self.summary(coach, now: Time.current)
      current = Subscriptions.visible_to_coach(coach).where(status: Clients::CURRENT_STATUSES)
      {
        plansToWrite: plans_to_write(current),
        unreadChats: unread_chats(coach),
        activeClients: current.count,
        dueToYouPiastres: Earnings.summary(coach)[:summary][:netPiastres],
        newClients: new_clients(current, now),
        bestSeller: best_seller(coach, now),
        endingSoon: ending_soon(coach, now)
      }
    end

    # Clients who answered and wait for a plan; the one waiting longest is next.
    def self.plans_to_write(current)
      waiting = current.where(status: "awaiting_plan").includes(:client)
                       .order(Arel.sql("questionnaire_submitted_at ASC NULLS LAST, subscriptions.created_at ASC"))
                       .to_a
      first = waiting.first
      {
        count: waiting.size,
        next: first && { subscriptionId: first.id, clientId: first.client_id, clientName: first.client.full_name,
                         answeredAt: first.questionnaire_submitted_at&.iso8601 },
        otherNames: waiting.drop(1).map { |s| s.client.full_name }
      }
    end
    private_class_method :plans_to_write

    # Conversations with client messages the coach hasn't read (Chat's unread rule), newest first.
    def self.unread_chats(coach)
      unread = Conversation.nutrition.joins(:subscription).where(subscriptions: { coach_id: coach.id })
                           .includes(subscription: :client)
                           .order(Arel.sql("conversations.last_message_at DESC NULLS LAST"))
                           .select { |conversation| Chat.unread_count(conversation).positive? }
      { count: unread.size, names: unread.map { |c| c.subscription.client.full_name } }
    end
    private_class_method :unread_chats

    def self.new_clients(current, now)
      current.where(created_at: (now - WINDOW)..).includes(:client, :coach_package)
             .order(created_at: :desc, id: :desc).limit(NEW_CLIENTS_SHOWN)
             .map do |s|
        { subscriptionId: s.id, clientId: s.client_id, clientName: s.client.full_name,
          packageName: s.coach_package&.name, status: APP_STATUSES.fetch(s.status),
          subscribedAt: s.created_at.iso8601, answeredAt: s.questionnaire_submitted_at&.iso8601 }
      end
    end
    private_class_method :new_clients

    # Paid subscriptions of the window (Earnings' paid payments), counted per package; nil with none.
    def self.best_seller(coach, now)
      counts = Earnings.paid_payments(coach).where(paid_at: (now - WINDOW)..)
                       .where.not(subscriptions: { package_id: nil })
                       .group("subscriptions.package_id").count("DISTINCT subscriptions.id")
      return nil if counts.empty?

      packages = CoachPackage.where(id: counts.keys).index_by(&:id)
      ranked = counts.sort_by { |id, sold| [ -sold, packages[id].name.to_s, id ] }
      top_id, top_sold = ranked.first
      top = packages[top_id]
      { packageId: top.id, name: top.name, pricePiastres: top.price_piastres, sold: top_sold,
        totalSold: counts.values.sum,
        others: ranked.drop(1).map { |id, sold| { name: packages[id].name, sold: sold } } }
    end
    private_class_method :best_seller

    def self.ending_soon(coach, now)
      coach.subscriptions.where(status: "active", ends_at: now..(now + ENDING_SOON))
           .includes(:client).order(:ends_at, :id)
           .map { |s| { subscriptionId: s.id, clientName: s.client.full_name, endsAt: s.ends_at.iso8601 } }
    end
    private_class_method :ending_soon
  end
end
