# Which sports clients see, one row per sport. The Node API owns the table (0114) and reads it. A missing row counts as shown.
# Clients only: coaches can still choose a hidden sport.
class AppSport < ApplicationRecord
  self.primary_key = "sport"

  belongs_to :updated_by_admin, class_name: "AdminUser", optional: true
end
