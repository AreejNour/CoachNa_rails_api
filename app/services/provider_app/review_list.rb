module ProviderApp
  # The provider's rating summary plus their visible client reviews, newest first. Reviews live in
  # the Node-owned table for the provider's kind: gym_reviews for gyms, training_reviews otherwise.
  #
  # An academy's score is the average of its coaches' score and its branches' score; until a branch is
  # rated it is the coaches' score. Same rule as coaches_api src/training/academy-score.ts: clients and
  # the academy must see one number.
  module ReviewList
    def self.call(provider)
      scope = provider.kind == "gym" ? provider.gym_reviews : provider.training_reviews
      with = provider.kind == "gym" ? :client : %i[client coach]
      reviews = scope.where(status: "visible").includes(*with).order(created_at: :desc, id: :desc).to_a
      academy = provider.kind == "academy"
      stars = academy ? provider.branch_reviews.where(status: "visible").includes(:branch, :client).order(created_at: :desc, id: :desc).to_a : []
      given = stars.select(&:booking_id).index_by { |star| [ star.client_id, star.booking_id ] }

      {
        summary: summary(provider, reviews, stars),
        branchScores: academy ? branch_scores(provider, stars) : [],
        reviews: reviews.map { |review| json(review, given[[ review.client_id, review.try(:booking_id) ]]) },
        # Clients who rated the branch and not the coach.
        branchOnly: (stars - reviews.filter_map { |review| given[[ review.client_id, review.try(:booking_id) ]] }).map { |star| branch_json(star) }
      }
    end

    # The score clients see. Without the lists, only the stars are read.
    def self.summary(provider, reviews = nil, stars = nil)
      academy = provider.kind == "academy"
      reviews ||= (provider.kind == "gym" ? provider.gym_reviews : provider.training_reviews).where(status: "visible").select(:id, :rating).to_a
      stars ||= academy ? provider.branch_reviews.where(status: "visible").select(:id, :rating).to_a : []
      coaches = average(reviews)
      branches = average(stars)
      {
        averageRating: one_decimal(coaches && branches ? (coaches + branches) / 2 : coaches),
        reviewCount: reviews.size,
        # The two parts, for an academy only.
        **(academy ? { coaches: rating(reviews), branches: rating(stars) } : {})
      }
    end

    # `star` is the branch rating given after the same session, if any.
    def self.json(review, star = nil)
      {
        id: review.id,
        rating: review.rating,
        body: review.body,
        # Training only: what the client ticked (keys) and the academy coach it is about.
        tags: review.try(:tags) || [],
        coachId: review.try(:coach_id),
        coachName: review.try(:coach)&.name,
        branchId: star&.branch_id,
        branchName: star&.branch&.name,
        branchRating: star&.rating,
        reviewerFirstName: review.client.full_name.to_s.split.first || "",
        createdAt: review.created_at.iso8601
      }
    end

    def self.branch_json(star)
      { id: star.id, branchId: star.branch_id, branchName: star.branch&.name, branchRating: star.rating,
        reviewerFirstName: star.client.full_name.to_s.split.first || "", createdAt: star.created_at.iso8601 }
    end

    # Every open branch with its own stars, rated or not.
    def self.branch_scores(provider, stars)
      by_branch = stars.group_by(&:branch_id)
      provider.branches.active.order(:created_at).map do |branch|
        { id: branch.id, name: branch.name, **rating(by_branch.fetch(branch.id, [])) }
      end
    end

    def self.rating(rows) = { averageRating: one_decimal(average(rows)), reviewCount: rows.size }

    # Unrounded; nil when there are none.
    def self.average(rows) = rows.empty? ? nil : rows.sum(&:rating).to_f / rows.size

    # Rounds like the API's Math.round(n * 10) / 10.
    def self.one_decimal(number) = number && (number * 10).round / 10.0
    private_class_method :branch_json, :branch_scores, :rating, :average, :one_decimal
  end
end
