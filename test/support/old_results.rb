# The Results of before finished sessions (git HEAD, word for word but for its name): a session counted once its start time passed.
# Only for the comparison test (finished_results_comparison_test.rb); delete with it.
module ProviderApp
  # The owner's figures for a period. A session counts once it has started with at least one client booked; people are
  # counted once, a child as a person of their own. Ratings are for all time: the number clients see.
  module OldResults
    HELD = "session_slots.status = 'open' AND session_slots.starts_at < :now AND " \
           "EXISTS (SELECT 1 FROM bookings WHERE bookings.slot_id = session_slots.id AND bookings.status = 'booked')".freeze

    module_function

    def overview(provider, filters)
      held = held(provider, filters)
      by_coach = held.group(:coach_id).count
      ratings = provider.training_reviews.where(status: "visible").group(:coach_id).pluck(:coach_id, Arel.sql("SUM(rating)"), Arel.sql("COUNT(*)"))
                        .to_h { |id, *sum_and_count| [ id, sum_and_count ] }
      coaches = provider.gym_users.order(is_owner: :desc, created_at: :asc).filter_map do |member|
        ids = ids_of(member)
        sessions = by_coach.values_at(*ids).compact.sum
        next if sessions.zero? && (member.status == "removed" || !member.coaches)

        # A private coach's reviews carry no coach.
        sum, count = ratings.values_at(*ids).compact.transpose.map(&:sum)
        { id: member.id, name: member.name, isOwner: member.is_owner, removed: member.status == "removed", sessions: sessions,
          rating: count && (sum.to_f / count).round(1), reviewCount: count.to_i }
      end
      { sessions: by_coach.values.sum, clients: people(held), rating: ReviewList.summary(provider).slice(:averageRating, :reviewCount),
        coaches: coaches }
    end

    def coach(provider, member, filters)
      held = held(provider, filters).where(coach_id: ids_of(member))
      marks = bookings(held).group(:attendance).count
      zone = ScheduleTime::ZONE
      {
        coach: { id: member.id, name: member.name, isOwner: member.is_owner, removed: member.status == "removed", sports: member.sport_keys },
        sessions: held.count, clients: people(held),
        attendance: { attended: marks["attended"].to_i, missed: marks["missed"].to_i, unmarked: marks[nil].to_i },
        # Sessions on each Cairo day that had any.
        days: held.pluck(:starts_at).map { _1.in_time_zone(zone).to_date.iso8601 }.tally.sort.to_h,
        rating: rating_of(provider, member)
      }
    end

    def held(provider, f)
      slots = provider.session_slots.where(HELD, now: Time.current)
      slots = slots.where("session_slots.starts_at >= ?", time(f[:from])) if f[:from].present?
      slots = slots.where("session_slots.starts_at < ?", time(f[:to])) if f[:to].present?
      f[:branch_id].present? ? slots.where(branch_id: f[:branch_id]) : slots
    end

    def bookings(held) = Booking.active.where(slot_id: held.select(:id))
    def people(held) = bookings(held).distinct.pluck(:client_id, :child_id).size

    # The owner's own sessions may carry no coach.
    def ids_of(member) = member.is_owner ? [ member.id, nil ] : [ member.id ]

    def rating_of(provider, member)
      reviews = provider.training_reviews.where(status: "visible", coach_id: ids_of(member))
      stars = reviews.group(:rating).count
      count = stars.values.sum
      { averageRating: count.zero? ? nil : (stars.sum { |star, n| star * n }.to_f / count).round(1), reviewCount: count,
        stars: 5.downto(1).to_h { [ _1.to_s, stars[_1].to_i ] } }
    end

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      CoachApp::Input.invalid!
    end

    private_class_method :held, :bookings, :people, :ids_of, :rating_of, :time
  end
end
