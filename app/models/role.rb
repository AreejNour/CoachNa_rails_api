class Role < ApplicationRecord
  PERMISSIONS = %w[branch.edit packages.manage members.view reviews.reply staff.manage branches.manage schedule.manage].freeze
  GYM_WIDE    = %w[staff.manage branches.manage].freeze

  belongs_to :provider
  has_many :user_branch_roles, dependent: :destroy

  validates :name, presence: true, uniqueness: { scope: :provider_id }
  validate  :permissions_are_valid

  # Creates (idempotently) the two built-in system roles for a provider.
  def self.seed_system!(provider)
    [
      { name: "Manager", permissions: %w[branch.edit packages.manage members.view reviews.reply schedule.manage] },
      { name: "Staff",   permissions: %w[members.view reviews.reply] }
    ].each do |attrs|
      find_or_create_by!(provider: provider, name: attrs[:name]) do |r|
        r.is_system  = true
        r.permissions = attrs[:permissions]
      end
    end
  end

  private

  def permissions_are_valid
    return unless permissions.is_a?(Array)

    invalid = permissions - PERMISSIONS
    if invalid.any?
      errors.add(:permissions, "contains invalid permission(s): #{invalid.join(', ')}")
    end
  end
end
