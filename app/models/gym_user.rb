class GymUser < ApplicationRecord
  belongs_to :provider
  # Set by AcademyCoaches.add! and Admin::ProviderCreation (not stored): whether the WhatsApp invite was queued.
  attr_accessor :invite_sms_sent
  has_many :user_branch_roles
  has_many :sport_document_files
  # An academy coach's own sports (0-5): #sport_keys, #sport_ids, #sport_ids=.
  include HasSports
  has_sports :coach_sports, :gym_user_id
  has_many :coach_branches, dependent: :destroy
  has_many :assigned_branches, through: :coach_branches, source: :branch

  # Emails are compared in lower case, however the old rows were typed.
  def self.email_taken?(email, except_id: nil)
    where.not(id: except_id).exists?([ "lower(email) = ?", email.to_s.downcase ])
  end

  scope :owner, -> { where(is_owner: true) }
  # Members who haven't been removed from the provider.
  scope :current, -> { where.not(status: "removed") }
  # Members who coach ("I also coach" for an academy owner).
  scope :coaching, -> { current.where(coaches: true) }

  # Only active members may log in or refresh (invited ones haven't activated; removed ones are out), and only with
  # app access (A2: the owner can switch a coach's off).
  def can_sign_in?
    status == "active" && password_hash.present? && app_access?
  end

  # A2: whether this member may use the coach app (owners always may: a CHECK in Node migration 0132).
  # TODO(A2 integration): `self[:app_access]` is nil until 0132 is applied; then this is the column's own reader.
  def app_access? = app_access

  # A provider that's out of business (suspended, rejected, deactivated) locks its coaches out; the
  # owner still signs in to see their status screen.
  BLOCKED_PROVIDER_STATUSES = %w[suspended rejected deactivated deleted].freeze

  def academy_blocked?
    !is_owner && BLOCKED_PROVIDER_STATUSES.include?(provider.status)
  end
end
