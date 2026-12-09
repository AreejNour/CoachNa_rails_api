# The `support_tickets` table is owned by the Node API (migration 0043). A thread between one
# patient or coach (the opener) and CoachNa support. Node serves patients; Rails serves coaches
# and the admin queue. `opener_last_read_at` is the opener's read cursor for support's replies.
class SupportTicket < ApplicationRecord
  TOPICS = %w[payment subscription coach_or_client app other].freeze
  STATUSES = %w[open in_progress answered resolved closed].freeze
  # Waiting for support: the admin default filter and the nav badge.
  NEEDS_ATTENTION = %w[open in_progress].freeze
  OPENER_TYPES = %w[client coach].freeze

  has_many :messages, -> { order(:created_at, :id) }, class_name: "SupportMessage", foreign_key: :ticket_id,
                                                      inverse_of: :ticket, dependent: :destroy
  belongs_to :subscription, optional: true
  belongs_to :payment, optional: true

  scope :opened_by, ->(type, id) { where(opener_type: type, opener_id: id) }

  # The Client or Coach who opened it.
  def opener
    @opener ||= (opener_type == "coach" ? Coach : Client).find_by(id: opener_id)
  end
end
