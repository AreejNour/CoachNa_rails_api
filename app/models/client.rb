# The `clients` table is owned by the Node API (client app sign-up). Rails reads it for the admin
# panel and, in M37b, writes `status` (suspend / reactivate / deactivate via Admin::ClientDecision).
class Client < ApplicationRecord
  # Deleted by themselves from the client app (Node, 0109): status `deactivated` with `deleted_at`, and nothing private left.
  scope :kept, -> { where(deleted_at: nil) }

  def shown_status = deleted_at ? "deleted_by_client" : status

  has_one :client_health_profile
  has_many :subscriptions
  # The buyer whose group booking made this account (source 'group_booking', Node migration 0135).
  belongs_to :invited_by, class_name: "Client", foreign_key: :invited_by_client_id, optional: true

  # No password yet: made for a friend in a group booking, claimed when they sign up with this phone.
  def quiet? = password_hash.nil?
  has_many :client_refresh_tokens
  has_many :client_addresses

  # Admin clients list (M37b): filter by account status; blank means "all".
  scope :for_status, ->(status) { where(status: status) if status.present? }

  # Admin clients list (M37b): free-text lookup across the client's name, phone, and email.
  # ILIKE wildcards in the term are escaped so they match literally.
  scope :search, lambda { |q|
    next if q.blank?

    where(*Admin::Search.condition(q, names: %w[full_name], phones: %w[phone], plain: %w[email]))
  }
end
