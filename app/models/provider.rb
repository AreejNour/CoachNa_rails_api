# The `providers` table is owned by this app (CoachNa_rails_api: ProviderApp mobile API + admin
# approval; schema in db/structure.sql). The Node API only reads it. Status lifecycle mirrors Coach.
class Provider < ApplicationRecord
  KINDS   = %w[gym trainer academy].freeze
  STATUSES = %w[incomplete pending_review approved rejected suspended deactivated].freeze
  # Who a trainer / academy is for: one or more of these (`audiences`). Each session picks one of
  # them; a single entry applies to every session (locked). `audience` is a summary kept in sync:
  # the one entry, or mixed for several.
  AUDIENCES        = %w[mixed women men kids].freeze
  LOCKED_AUDIENCES = %w[women men kids].freeze
  EDITABLE_STATUSES     = %w[incomplete].freeze
  SCHEDULABLE_STATUSES  = %w[incomplete approved].freeze
  # Sports stay editable after approval with no re-review (same rule as the schedule).
  SPORTS_EDITABLE_STATUSES = SCHEDULABLE_STATUSES
  # The academy's coaches list follows the same rule.
  COACHES_EDITABLE_STATUSES = SCHEDULABLE_STATUSES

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
  has_many :gym_reviews

  # Ages of the children a trainer / academy takes: both set, or both nil (not said).
  CHILD_AGES = (1..17)

  before_validation :sync_audiences
  validates :audience, inclusion: { in: AUDIENCES }
  validate :audiences_are_known
  validate :child_ages_make_a_range

  # Canonical order, no repeats, unknown values dropped.
  def self.normalize_audiences(list)
    wanted = Array(list).map(&:to_s)
    AUDIENCES.select { wanted.include?(_1) }
  end

  # The single summary value for a list: its one entry, or mixed for several.
  def self.audience_summary(list)
    list.size == 1 ? list.first : "mixed"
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

  def branch
    branches.order(:created_at).first
  end

  private

  # Writing `audiences` updates the summary; writing only the old `audience` (admin, older callers)
  # maps mixed to all four and a locked value to itself.
  def sync_audiences
    if will_save_change_to_audiences?
      self.audiences = Provider.normalize_audiences(audiences)
      self.audience = Provider.audience_summary(audiences) if audiences.any?
    elsif will_save_change_to_audience? && AUDIENCES.include?(audience)
      self.audiences = audience == "mixed" ? AUDIENCES.dup : [ audience ]
    end
  end

  def audiences_are_known
    errors.add(:audiences, "choose at least one") if audiences.blank?
    errors.add(:audiences, "unknown value") unless Array(audiences).all? { AUDIENCES.include?(_1) }
  end

  def child_ages_make_a_range
    return if child_min_age.nil? && child_max_age.nil?
    return if CHILD_AGES.cover?(child_min_age) && CHILD_AGES.cover?(child_max_age) && child_min_age <= child_max_age

    errors.add(:child_min_age, "must be a range within 1 to 17")
  end
end
