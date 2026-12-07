# One meal a client logged (shared table, written by the Node API; Rails only reads it).
class MealLog < ApplicationRecord
  belongs_to :client
  has_many :meal_log_items, -> { order(:position) }, dependent: nil
end
