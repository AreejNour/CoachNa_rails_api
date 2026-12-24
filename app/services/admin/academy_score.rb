module Admin
  # An academy's score as clients see it (ProviderApp::ReviewList.summary, coaches_api src/training/academy-score.ts): the
  # plain average of the coach reviews' average and the branch ratings' average; the coaches' average until a branch is rated;
  # none without a coach review. Only academies have branch ratings, so a private coach's score is their own reviews' average.
  module AcademyScore
    # Unrounded averages in, one decimal out (rounds like the API's Math.round(n * 10) / 10).
    def self.call(coaches, branches)
      return nil if coaches.nil?

      score = branches.nil? ? coaches.to_f : (coaches.to_f + branches.to_f) / 2
      (score * 10).round / 10.0
    end
  end
end
