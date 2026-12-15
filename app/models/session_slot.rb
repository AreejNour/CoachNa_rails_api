class SessionSlot < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true
  belongs_to :rule, class_name: "AvailabilityRule", optional: true
  has_many :bookings, foreign_key: :slot_id

  STATUSES = %w[open cancelled].freeze
  AUDIENCES = AvailabilityRule::AUDIENCES

  validates :audience, inclusion: { in: AUDIENCES }

  scope :open,     -> { where(status: "open") }
  scope :upcoming, -> { where("starts_at >= ?", Time.current) }
  # Somebody is booked in it, or is paying for it right now.
  scope :held, lambda {
    where("session_slots.booked_count > 0 OR session_slots.id IN (SELECT slot_id FROM bookings WHERE status IN ('booked', 'pending_payment'))")
  }
  # `closed_at`: takes no new bookings (its weekly time, coach or type is gone); whoever is in it stays. Once the
  # last of them leaves nobody can book it, so it doesn't take the coach's hour either.
  scope :standing, -> { where("session_slots.closed_at IS NULL OR session_slots.booked_count > 0") }

  def closed? = closed_at.present?

  # What coaches and admins see: a closed session nobody is left in is over, not an open time.
  def shown_status = closed? && booked_count.zero? ? "cancelled" : status

  # Moving the session or giving it to another coach, on purpose, puts it back on sale, unless the place no
  # longer offers its type, or its weekly time is switched off or was deleted.
  def reopen_if_offered
    self.closed_at = nil if closed? && provider.audiences.include?(audience) && (rule ? rule.published : rule_starts_at.nil?)
  end
end
