# One food line of a meal log (shared table, written by the Node API; Rails only reads it).
class MealLogItem < ApplicationRecord
  belongs_to :meal_log
end
