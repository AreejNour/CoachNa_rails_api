module ProviderApp
  # The provider's rating summary plus their visible client reviews, newest first. Reviews live in
  # the Node-owned table for the provider's kind: gym_reviews for gyms, training_reviews otherwise.
  module ReviewList
    def self.call(provider)
      scope = provider.kind == "gym" ? provider.gym_reviews : provider.training_reviews
      with = provider.kind == "gym" ? :client : %i[client coach]
      reviews = scope.where(status: "visible").includes(*with).order(created_at: :desc, id: :desc).to_a
      ratings = reviews.map(&:rating)

      {
        summary: {
          averageRating: ratings.empty? ? nil : (ratings.sum.to_f / ratings.size).round(1),
          reviewCount: ratings.size
        },
        reviews: reviews.map { |review| json(review) }
      }
    end

    def self.json(review)
      {
        id: review.id,
        rating: review.rating,
        body: review.body,
        # Training only: what the client ticked (keys) and the academy coach it is about.
        tags: review.try(:tags) || [],
        coachName: review.try(:coach)&.name,
        reviewerFirstName: review.client.full_name.to_s.split.first || "",
        createdAt: review.created_at.iso8601
      }
    end
  end
end
