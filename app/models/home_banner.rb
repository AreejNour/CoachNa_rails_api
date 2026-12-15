# The photo carousel at the top of the client app's Home, and (audience "coach") the one on the coach
# app's Home. The `home_banners` table is owned by the
# Node API (migration 0061), which serves the live banners to the app; the admin panel creates and
# edits them here, and puts the photos in the storage both backends share.
class HomeBanner < ApplicationRecord
  LIST_TARGETS = %w[nutrition_coaches private_coaches academies gyms kids_training].freeze
  TARGETS = (LIST_TARGETS + %w[coach provider]).freeze
  # Coach app screens a coach banner can open. coach_none: no button.
  COACH_TARGETS = %w[coach_packages coach_single_prices coach_branches coach_schedule coach_chats coach_reviews coach_none].freeze
  AUDIENCES = %w[client coach].freeze
  AUDIENCE_LABELS = { "client" => "Clients", "coach" => "Coaches" }.freeze
  TARGET_LABELS = {
    "nutrition_coaches" => "Nutrition coaches list", "private_coaches" => "Private coaches list",
    "academies" => "Academies list", "gyms" => "Gyms list",
    "kids_training" => "Find training for a child",
    "coach" => "One nutrition coach", "provider" => "One private coach, academy or gym",
    "coach_packages" => "Packages", "coach_single_prices" => "Single session prices",
    "coach_branches" => "Branches", "coach_schedule" => "Weekly hours", "coach_chats" => "Client chat",
    "coach_reviews" => "Reviews", "coach_none" => "Nothing (no button)"
  }.freeze
  # The app shows at most this many.
  MAX_LIVE = 8
  # The coach app shows at most this many.
  MAX_LIVE_COACH = 10
  # Admins type and read banner dates in Egypt's time.
  TIME_ZONE = ActiveSupport::TimeZone["Africa/Cairo"]

  belongs_to :created_by_admin, class_name: "AdminUser", optional: true

  before_validation :tidy
  before_create :place_last
  # Moved to the other audience: it goes last there, not into a stale slot.
  before_update :place_last_in_new_audience, if: :will_save_change_to_audience?

  validates :title_en, :title_ar, presence: true
  validates :cta_en, :cta_ar, presence: true, unless: :no_button?
  validates :title_en, :title_ar, length: { maximum: 60 }
  validates :cta_en, :cta_ar, length: { maximum: 20 }
  validates :tag_en, :tag_ar, length: { maximum: 24 }
  validates :audience, inclusion: { in: AUDIENCES }
  validates :target, inclusion: { in: ->(banner) { banner.allowed_targets } }
  validate :tag_pair
  validate :target_record_approved
  validate :ends_after_start

  scope :ordered, -> { order(:position, :created_at) }
  # What the app shows: switched on, inside its dates and, for one coach or provider, that one is
  # still approved (and, for a private coach or academy, one clients can find: Admin::ProviderGoLive).
  # Same rule as the Node API (home-banners.service.ts).
  scope :live, lambda { |now = Time.current, audience: nil|
    (audience ? where(audience: audience) : all)
      .where(active: true)
      .where("starts_at IS NULL OR starts_at <= ?", now)
      .where("ends_at IS NULL OR ends_at > ?", now)
      .where(<<~SQL.squish)
        home_banners.target NOT IN ('coach', 'provider')
        OR (home_banners.target = 'coach' AND EXISTS (
          SELECT 1 FROM coaches c WHERE c.id = home_banners.target_id AND c.status = 'approved'))
        OR (home_banners.target = 'provider' AND EXISTS (
          SELECT 1 FROM providers p WHERE p.id = home_banners.target_id AND p.status = 'approved' AND (p.kind = 'gym' OR (
            EXISTS (SELECT 1 FROM availability_rules r JOIN branches b ON b.id = r.branch_id AND b.status = 'active'
                    WHERE r.provider_id = p.id AND r.published)
            AND EXISTS (SELECT 1 FROM provider_packages k WHERE k.provider_id = p.id AND k.archived_at IS NULL AND k.session_count IS NOT NULL)))))
      SQL
  }

  # The targets this banner's audience may use.
  def allowed_targets
    audience == "coach" ? COACH_TARGETS : TARGETS
  end

  def status(now = Time.current)
    return "off" unless active
    return "scheduled" if starts_at && starts_at > now
    return "ended" if ends_at && ends_at <= now
    # Its coach or provider isn't approved, or clients can't find them: the app leaves it out.
    return "hidden" if %w[coach provider].include?(target) && !target_shown?

    "live"
  end

  def target_shown?
    record = target_record
    return false unless record&.status == "approved"

    !record.is_a?(Provider) || record.kind == "gym" || Admin::ProviderGoLive.missing(record).empty?
  end

  def target_record
    case target
    when "coach" then Coach.find_by(id: target_id)
    when "provider" then Provider.find_by(id: target_id)
    end
  end

  def target_label
    record = target_record
    record ? "#{TARGET_LABELS[target]}: #{record.try(:full_name) || record.name}" : TARGET_LABELS[target]
  end

  # Swaps places with the banner just before (:up) or after (:down) it. No-op at either end.
  def move!(direction)
    self.class.transaction do
      list = self.class.where(audience: audience).ordered.lock.to_a
      i = list.index(self)
      j = direction.to_sym == :up ? i - 1 : i + 1
      return if j.negative? || j >= list.size

      list[i], list[j] = list[j], list[i]
      list.each_with_index { |banner, index| banner.update_columns(position: index + 1) }
    end
  end

  private

  def tidy
    %i[title_en title_ar tag_en tag_ar cta_en cta_ar].each do |attr|
      self[attr] = self[attr].to_s.strip.presence
    end
    # No button: the columns are NOT NULL, so keep them empty rather than nil.
    self.cta_en = self.cta_ar = "" if no_button?
    self.target_id = nil unless %w[coach provider].include?(target)
  end

  # New banners go last, unless a position was given.
  def place_last
    self.position = (self.class.where(audience: audience).maximum(:position) || 0) + 1 if position.to_i.zero?
  end

  def place_last_in_new_audience
    self.position = 0
    place_last
  end

  def no_button?
    target == "coach_none"
  end

  def tag_pair
    return if tag_en.nil? == tag_ar.nil?

    errors.add(:base, "Tag needs both English and Arabic, or neither")
  end

  def target_record_approved
    return unless %w[coach provider].include?(target)
    return if target_record&.status == "approved"

    errors.add(:target_id, target == "coach" ? "Choose which coach (an approved one)" : "Choose which provider (an approved one)")
  end

  def ends_after_start
    return unless starts_at && ends_at && ends_at <= starts_at

    errors.add(:ends_at, "must be after the start")
  end
end
