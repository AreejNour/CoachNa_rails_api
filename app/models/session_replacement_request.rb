# One side's proposal of a new time after a private session was cancelled (table owned by the Node
# API, drizzle 0070). The other side accepts (a one-off session is made on the same subscription) or
# declines; an unanswered one expires at its proposed start. ProviderApp::Replacement owns the rules.
# cancel_kind "move": nobody cancelled; the client keeps the session unless the coach accepts the new time.
class SessionReplacementRequest < ApplicationRecord
  STATUSES = %w[pending accepted declined expired withdrawn].freeze

  belongs_to :booking
  belongs_to :provider
  belongs_to :client

  scope :pending, -> { where(status: "pending") }
  scope :moves, -> { where(cancel_kind: "move") }

  def move? = cancel_kind == "move"
end
