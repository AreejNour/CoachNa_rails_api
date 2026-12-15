# The `branch_reviews` table is owned by the Node API (migration 0098): a client's stars for an academy
# branch, once per branch and without words. Rails only reads it, for the academy's own reviews screen.
class BranchReview < ApplicationRecord
  belongs_to :client
  belongs_to :provider
  belongs_to :branch
end
