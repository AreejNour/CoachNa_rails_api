module ProviderApp
  # Packages per branch: PATCH /provider/packages-by { packagesBy } — the owner chooses "academy" (one list of packages and
  # single-session prices for every branch, as before) or "branch" (each branch its own). An academy's other coaches can't
  # (BaseController, 403).
  class PackagesByController < BaseController
    # JSON wrapping would nest the body under "packages_by"; the key is read from the top level.
    wrap_parameters false

    def update
      input = PackagesByInputValidator.call!(params)
      SavePackagesByOrchestrator.call(provider_id: current_provider.id, input: input)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
