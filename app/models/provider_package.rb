class ProviderPackage < ApplicationRecord
  belongs_to :provider
  # NULL: not known, goes with every sport. The apps get the key.
  belongs_to :sport, optional: true
  # Its branch when the provider's packages are per branch (packages_by 'branch', 0139); nil in academy mode.
  belongs_to :branch, optional: true
  def sport_key = sport&.key
  scope :active, -> { where(archived_at: nil) }
  # Packages per branch: with no branch (academy mode), or at a branch that is open; a hidden branch's packages aren't on sale.
  # Query shape: a correlated EXISTS on the package's own branch (branches_pkey), so only that branch row is read; measured on
  # coacha_measure_big 2026-12-24 (0.05 ms, against 1.6 ms and a full read of branches for an IN list). Approved with M1.
  scope :at_open_branch, -> {
    where("provider_packages.branch_id IS NULL OR EXISTS (SELECT 1 FROM branches b WHERE b.id = provider_packages.branch_id AND b.status = 'active')")
  }
end
