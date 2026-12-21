# The `providers` table is owned by this app (CoachNa_rails_api: ProviderApp mobile API + admin
# approval; schema in db/structure.sql). The Node API only reads it. Status lifecycle mirrors Coach.
class Provider < ApplicationRecord
  KINDS   = %w[gym trainer academy].freeze
  STATUSES = %w[incomplete pending_review approved rejected suspended deactivated deleted].freeze
  # `deleted`: the owner or private coach deleted the account from the coach app; nothing brings it back.
  # A private coach's place carries their own name: once deleted, no message to a client says it.
  def deleted_private_coach? = kind == "trainer" && status == "deleted"

  # The session types a trainer / academy can offer. `audiences` holds the ones they do, in this order;
  # `audience` is kept beside it for older readers: the type when there is one, else mixed.
  AUDIENCES = %w[mixed women men kids].freeze
  EDITABLE_STATUSES     = %w[incomplete].freeze
  SCHEDULABLE_STATUSES  = %w[incomplete approved].freeze
  # Sports stay editable after approval with no re-review (same rule as the schedule).
  SPORTS_EDITABLE_STATUSES = SCHEDULABLE_STATUSES
  # The academy's coaches list follows the same rule.
  COACHES_EDITABLE_STATUSES = SCHEDULABLE_STATUSES

  # A private coach's or academy's weekly times: also while CoachNa reviews them, the best time to add them.
  def week_editable?
    SCHEDULABLE_STATUSES.include?(status) || (status == "pending_review" && kind != "gym")
  end

  has_many :provider_status_changes
  has_many :photos, class_name: "ProviderPhoto", dependent: :destroy
  has_many :branches
  has_many :gym_users
  has_many :roles
  has_many :provider_packages, dependent: :destroy
  has_many :documents, dependent: :destroy
  has_many :availability_rules, dependent: :destroy
  has_many :session_slots, dependent: :destroy
  has_many :training_reviews
  # A private coach's one sport, or an academy's list: #sport_keys, #sport_ids, #sport_ids=.
  include HasSports
  has_sports :provider_sports, :provider_id
  has_many :branch_reviews
  has_many :gym_reviews

  # Ages of the children a trainer / academy takes: both set, or both nil (not said).
  CHILD_AGES = (1..17)

  validates :audience, inclusion: { in: AUDIENCES }
  validate :audiences_are_known
  validate :child_ages_make_a_range

  # The list in the order of AUDIENCES, with `audience` following it.
  def audiences=(value)
    list = Array(value)
    super((list - AUDIENCES).empty? ? AUDIENCES & list : list)
    self[:audience] = audiences.one? ? audiences.first : "mixed"
  end

  # Setting only `audience` still works: one type, or mixed for all of them.
  def audience=(value)
    super
    self[:audiences] = value == "mixed" ? AUDIENCES : [ value ]
  end

  # { min:, max: } or nil.
  def child_ages
    child_min_age && child_max_age && { min: child_min_age, max: child_max_age }
  end

  scope :for_status, ->(status) { where(status: status) if status.present? }
  scope :search, ->(query) {
    if query.present?
      owners_sql, owners_binds = Admin::Search.condition(query, phones: %w[phone], plain: %w[email])
      by_name_sql, by_name_binds = Admin::Search.condition(query, names: %w[name])
      where(
        "(#{by_name_sql}) OR id IN (SELECT provider_id FROM gym_users WHERE #{owners_sql.presence || 'FALSE'})",
        by_name_binds.merge(owners_binds)
      )
    end
  }

  def owner
    @owner ||= gym_users.detect(&:is_owner?)
  end

  # The branch the profile's own text, pin and hours belong to: the oldest one clients can see (they read that
  # one), else the oldest. A gym's is always its oldest.
  def branch
    all = branches.order(:created_at)
    (all.active.first unless kind == "gym") || all.first
  end

  private

  def audiences_are_known
    return if audiences.present? && (audiences - AUDIENCES).empty?

    errors.add(:audiences, "must be one or more of #{AUDIENCES.join(', ')}")
  end

  def child_ages_make_a_range
    return if child_min_age.nil? && child_max_age.nil?
    return if CHILD_AGES.cover?(child_min_age) && CHILD_AGES.cover?(child_max_age) && child_min_age <= child_max_age

    errors.add(:child_min_age, "must be a range within 1 to 17")
  end
end
