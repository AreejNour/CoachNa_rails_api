module ProviderApp
  class PackagesController < BaseController
    def index
      context  = ProviderApp::PackageFit.context(current_provider) unless current_provider.kind == "gym"
      packages = current_provider.provider_packages.active.includes(:sport).order(:created_at)
                                 .map { ProviderApp::PackageJson.call(_1, provider: current_provider, context: context) }
      render_success({ packages: packages })
    end

    def create
      authorize!("packages.manage")
      attrs = ProviderApp::PackageParams.create(params, kind: current_provider.kind)
      attrs = ProviderApp::SessionSport.package_attrs(current_provider, attrs)
      pkg, fit = locked do |packages_by|
        attrs = attrs.merge(branch_id: branch_for(packages_by))
        fit   = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs)
        [ current_provider.provider_packages.create!(attrs), fit ]
      end
      render_success({ package: ProviderApp::PackageJson.call(pkg, provider: current_provider, fit: fit) }, status: :created)
    end

    def update
      authorize!("packages.manage")
      pkg   = find_package!
      attrs = ProviderApp::PackageParams.create(params, kind: current_provider.kind)
      attrs = ProviderApp::SessionSport.package_attrs(current_provider, attrs, package: pkg)
      fit = locked do |packages_by|
        attrs = attrs.merge(branch_id: branch_for(packages_by, current: pkg.branch_id))
        sold_branch_fixed!(pkg, attrs[:branch_id])
        fit = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs, package: pkg)
        pkg.update!(attrs)
        fit
      end
      render_success({ package: ProviderApp::PackageJson.call(pkg, provider: current_provider, fit: fit) })
    end

    def destroy
      authorize!("packages.manage")
      pkg = find_package!
      pkg.update!(archived_at: Time.current)
      render_success({})
    end

    private

    # Packages per branch, lock L1 (approved by the project owner 2026-12-24): the provider row FOR SHARE, so a package is
    # never saved while the owner switches packages_by (PackagesByWriter takes it FOR NO KEY UPDATE); the setting is read
    # after the lock. Gyms keep their packages as before (no branch).
    def locked
      return yield("academy") if current_provider.kind == "gym"

      ActiveRecord::Base.transaction do
        packages_by = ActiveRecord::Base.lease_connection.select_value(
          ActiveRecord::Base.sanitize_sql_array([ "SELECT packages_by FROM providers WHERE id = ? FOR SHARE", current_provider.id ]),
          "Packages by share lock"
        )
        yield packages_by
      end
    end

    def branch_for(packages_by, current: nil)
      ProviderApp::PackageParams.branch_id(params, provider: current_provider, packages_by: packages_by, current: current)
    end

    # Query shape: EXISTS on subscriptions_provider_package_idx (0.24 ms, Task 0). Approved 2026-12-24.
    # Accepted risk (review 2026-12-24, CLAUDE.md section 8): a client checkout committing between this check and the update
    # can let an unsold package's branch change while its first sale is being made. Rare (owner and client at the same
    # second); no lock on the package row, to keep checkout unchanged.
    def sold_branch_fixed!(pkg, branch_id)
      return if pkg.branch_id == branch_id
      return unless Subscription.where(provider_package_id: pkg.id).exists?

      raise ApiError.new(409, "The branch can't change after a sale.")
    end

    def find_package!
      current_provider.provider_packages.find_by(id: params[:id]) ||
        raise(ApiError.new(404, "not found"))
    end
  end
end
