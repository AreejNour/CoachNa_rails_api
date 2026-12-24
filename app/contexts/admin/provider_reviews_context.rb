# Query shape, owner decisions 2026-12-24 (milestone 7b, https://claude.ai/artifact/RZ2cpsrzbA8F1LznzaTQRp):
# the list: the next 51 reviews newest first, optionally of one status (training_reviews_created_idx; a status
# filter skips other statuses on it: no status index, owner 2026-12-24, about 0.6 s for Hidden at 100,000 reviews), names by id (preload); a place's tab: its score and stars from shown reviews and its newest
# 21 reviews (training_reviews_provider_status_idx); the score clients see adds the average of its visible branch ratings
# (branch_reviews_provider_status_idx, owner decision A 2026-12-24, Admin::AcademyScore). No total, no search. Locks: none (reads only).
module Admin
  # Reviews clients wrote about academies and private coaches.
  class ProviderReviewsContext < ApplicationContext
    PER_PAGE = 50
    TAB_PER_PAGE = 20
    STATUSES = { "visible" => "Shown", "hidden" => "Hidden" }.freeze

    Page = Data.define(:rows, :page, :next_page)
    Place = Data.define(:score, :shown, :stars, :rows, :page, :next_page)

    def self.load(page:, status: nil)
      scope = TrainingReview.all
      scope = scope.where(status: status) if status
      rows = scope.includes(:client, :provider, :coach).order(created_at: :desc, id: :desc)
                  .offset((page - 1) * PER_PAGE).limit(PER_PAGE + 1).to_a
      Page.new(rows: rows.first(PER_PAGE), page: page, next_page: rows.size > PER_PAGE)
    end

    STARS_SQL = <<~SQL.freeze
      SELECT rating, count(*) AS n FROM training_reviews WHERE provider_id = :provider_id AND status = 'visible' GROUP BY rating
    SQL

    BRANCHES_SQL = <<~SQL.freeze
      SELECT avg(rating) AS average FROM branch_reviews WHERE provider_id = :provider_id AND status = 'visible'
    SQL

    def self.for_place(provider_id:, page:)
      stars = rows(STARS_SQL, provider_id: provider_id).to_h { [ _1["rating"].to_i, _1["n"].to_i ] }
      shown = stars.values.sum
      coaches = shown.positive? ? stars.sum { |r, n| r * n }.fdiv(shown) : nil
      score = AcademyScore.call(coaches, coaches && rows(BRANCHES_SQL, provider_id: provider_id).first["average"]&.to_f)
      list = TrainingReview.where(provider_id: provider_id).includes(:client, :coach).order(created_at: :desc, id: :desc)
                           .offset((page - 1) * TAB_PER_PAGE).limit(TAB_PER_PAGE + 1).to_a
      Place.new(score: score, shown: shown, stars: (1..5).to_h { [ _1, stars.fetch(_1, 0) ] }, rows: list.first(TAB_PER_PAGE),
                page: page, next_page: list.size > TAB_PER_PAGE)
    end
  end
end
