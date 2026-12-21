# The `subscriptions` table is owned by the Node API. Rails reads a coach's subscribers. Rows are
# polymorphic (partner_type 'coach'|'gym'); the coach admin views show coach rows only.
class Subscription < ApplicationRecord
  # Optional: a 'gym' subscription has no coach (it uses provider_id instead).
  belongs_to :coach, optional: true
  belongs_to :client
  belongs_to :child, class_name: "ClientChild", optional: true # training bought for a child; nil = the client
  belongs_to :coach_package, foreign_key: :package_id, optional: true, inverse_of: false
  belongs_to :promo_code, optional: true
  # A private coach's or academy's package; nil for one session bought on its own.
  belongs_to :provider_package, optional: true
  # NULL: not known, goes with every sport. The apps get the key.
  belongs_to :sport, optional: true
  def sport_key = sport&.key

  # Coach subscriptions only — gym memberships get their own admin view later.
  scope :coaches_only, -> { where(partner_type: "coach") }
  has_many :plans
  has_many :payments
  has_one :conversation

  # Admin lists' default view: leaves out checkouts nobody paid for, i.e. `checkout_open` (the card
  # form is open) and replaced checkouts (the Node API closed them with payment failed / `replaced`
  # when the client subscribed again, e.g. to apply a promo code).
  scope :listed, lambda {
    replaced = Payment.where(status: "failed", failure_reason: "replaced").where.not(subscription_id: nil)
    where.not(status: "checkout_open").where.not(id: replaced.select(:subscription_id))
  }

  # The statuses that become `ended` when the time runs out. The Node worker writes that; until it has, a
  # subscription past its end is already over everywhere here. Gym memberships are left as they are.
  RUNNING_STATUSES = %w[awaiting_questionnaire awaiting_plan active].freeze

  scope :not_over, ->(now = Time.current) { where("subscriptions.partner_type = 'gym' OR subscriptions.ends_at > ?", now) }

  def over?(now = Time.current)
    partner_type != "gym" && RUNNING_STATUSES.include?(status) && ends_at <= now
  end

  # The status people see.
  def display_status = over? ? "ended" : status

  # Not a lifecycle status: the admin filter for subscriptions with a paid payment partly refunded.
  PARTLY_REFUNDED = "partly_refunded".freeze

  # Admin overview (M36): filter by lifecycle status. Blank means "all", the `listed` view; a
  # status filter shows every row with that status (`display_status`); "partly_refunded" shows those with a
  # payment still paid that has refunds.
  scope :for_status, lambda { |status|
    next listed if status.blank?
    next where(status: status).not_over if RUNNING_STATUSES.include?(status)
    next where(status: status).or(where(status: RUNNING_STATUSES).where.not(id: not_over.select(:id))) if status == "ended"
    next where(status: status) unless status == PARTLY_REFUNDED

    partly = Payment.where(status: "paid", id: PaymentRefund.select(:payment_id)).select(:subscription_id)
    where(id: partly)
  }

  # Admin overview (M36): free-text lookup across the client's name/phone and the coach's name.
  # ILIKE wildcards in the term are escaped so they match literally.
  scope :search, lambda { |q|
    next if q.blank?

    joins(:client, :coach).where(
      *Admin::Search.condition(q, names: %w[clients.full_name coaches.full_name], phones: %w[clients.phone])
    )
  }
end
