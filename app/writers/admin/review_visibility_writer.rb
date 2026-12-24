# Locks: none. One guarded change of one review: it changes only if the review is still in the state the admin saw
# (owner decision 2026-12-24, milestone 7b, option 3). The same change Reports makes when it hides a review.
module Admin
  # Shows or hides one review of an academy or private coach. True when it changed, false when it was already so.
  class ReviewVisibilityWriter
    def self.save!(review_id:, to:)
      from = to == "hidden" ? "visible" : "hidden"
      TrainingReview.where(id: review_id, status: from).update_all(status: to) == 1
    end
  end
end
