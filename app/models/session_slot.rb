class SessionSlot < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true
  belongs_to :rule, class_name: "AvailabilityRule", optional: true
  # NULL: not known, goes with every sport. The apps get the key.
  belongs_to :sport, optional: true
  def sport_key = sport&.key
  has_many :bookings, foreign_key: :slot_id

  STATUSES = %w[open cancelled].freeze
  AUDIENCES = AvailabilityRule::AUDIENCES

  validates :audience, inclusion: { in: AUDIENCES }, unless: -> { kind.nil? && has_attribute?(:decided_at) } # C: undecided

  scope :open,     -> { where(status: "open") }
  scope :upcoming, -> { where("starts_at >= ?", Time.current) }
  # Whether the session has a booking like this. Asked session by session, through the index on `bookings.slot_id`:
  # `id IN (SELECT slot_id FROM bookings)` reads the bookings of every provider. `OFFSET 0` keeps Postgres from turning
  # it back into that.
  BOOKING_EXISTS = ->(like) { "EXISTS (SELECT 1 FROM bookings WHERE bookings.slot_id = session_slots.id AND #{like} OFFSET 0)" }
  private_constant :BOOKING_EXISTS

  # Somebody is booked in it, or is paying for it right now.
  scope :held, -> { where("session_slots.booked_count > 0 OR #{BOOKING_EXISTS["status IN ('booked', 'pending_payment')"]}") }
  scope :with_booking, ->(*statuses) { where(BOOKING_EXISTS["status IN (?)"], statuses) }
  # No booking at all, not even a cancelled one.
  scope :never_booked, -> { where("NOT #{BOOKING_EXISTS["TRUE"]}") }
  scope :ever_booked, -> { where(BOOKING_EXISTS["TRUE"]) }
  # `closed_at`: takes no new bookings (its weekly time, coach or type is gone); whoever is in it stays. Once the
  # last of them leaves nobody can book it, so it doesn't take the coach's hour either.
  scope :standing, -> { where("session_slots.closed_at IS NULL OR session_slots.booked_count > 0") }

  def closed? = closed_at.present?
  # C (migration 0134): a session of an open weekly time has no kind or audience until its first booking decides it.
  def decided? = !kind.nil?
  # decided_at's column default is now() (a fixed time's session is decided when it is made): an undecided one must send its NULL.
  before_create { attribute_will_change!("decided_at") if kind.nil? && has_attribute?(:decided_at) && decided_at.nil? }

  # What coaches and admins see: a closed session nobody is left in is over, not an open time.
  def shown_status = closed? && booked_count.zero? ? "cancelled" : status

  # Moving the session or giving it to another coach, on purpose, puts it back on sale, unless the place no
  # longer offers its type, or its weekly time is switched off or was deleted.
  def reopens?(provider) = closed? && provider.audiences.include?(audience) && (rule ? rule.published : rule_starts_at.nil?)
end
