# A document CoachNa requires for a sport (table from Node migration 0111): the team's own list, on the admin page Sport
# documents. A removed one keeps its row and files, and isn't asked for any more.
class SportDocument < ApplicationRecord
  NAME_MAX = 60

  belongs_to :sport
  def sport_key = sport&.key

  scope :active, -> { where(archived_at: nil) }

  def name = { en: name_en, ar: name_ar }
end
