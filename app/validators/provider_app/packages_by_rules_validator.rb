module ProviderApp
  # Packages per branch: whether the provider may change how its packages are set, from what PackagesByContext loaded. An
  # academy's coaches never get here (BaseController, 403).
  class PackagesByRulesValidator
    KINDS = %w[academy trainer].freeze

    def self.call!(loaded, input)
      raise ApiError.new(404, "not found") unless loaded
      raise ApiError.new(409, "not allowed") unless KINDS.include?(loaded.kind)
      # Owner, 2026-12-24: only with no packages on sale (archived ones don't count).
      raise ApiError.new(409, "Remove your packages first.") if loaded.active_packages && input.packages_by != loaded.packages_by
      # With one branch there is nothing to set per branch (owner, 2026-12-24).
      raise ApiError.new(409, "Add a second branch first.") if input.packages_by == "branch" && loaded.active_branches < 2
    end
  end
end
