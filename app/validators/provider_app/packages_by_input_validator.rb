module ProviderApp
  # Packages per branch: the request to choose how packages and single-session prices are set: `packagesBy` is "academy"
  # (one list for every branch) or "branch" (each branch its own).
  class PackagesByInputValidator
    CHOICES = %w[academy branch].freeze
    Input = Data.define(:packages_by)

    def self.call!(params)
      value = params[:packagesBy]
      raise ApiError.new(400, "validation failed") unless value.is_a?(String) && CHOICES.include?(value)

      Input.new(packages_by: value)
    end
  end
end
