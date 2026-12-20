# A message of the training chat, or a training review, that somebody reported. The `content_reports` table is owned by the Node
# API (migration 0110): clients write to it there, staff here, and the team decides in the admin panel.
class ContentReport < ApplicationRecord
  TARGET_TYPES = %w[message review].freeze
  REASONS = %w[rude sexual threat spam other].freeze
  MAX_DETAILS = 500

  scope :open, -> { where(status: "open") }
end
