# A card a sport asks of an academy's coach (table from Node migration 0102; clients see the approved ones). At most one
# approved and one open (waiting or rejected) card of a kind: a new one waits beside the approved one until it is checked.
class CoachCard < ApplicationRecord
  KINDS = %w[lifeguard swim_instructor].freeze
  belongs_to :gym_user
  validates :kind, inclusion: { in: KINDS }
end
