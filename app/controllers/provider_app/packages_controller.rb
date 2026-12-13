module ProviderApp
  class PackagesController < BaseController
    def index
      rules    = ProviderApp::PackageFit.rules_for(current_provider)
      packages = current_provider.provider_packages.active.order(:created_at)
                                 .map { ProviderApp::PackageJson.call(_1, rules: rules) }
      render_success({ packages: packages })
    end

    def create
      authorize!("packages.manage")
      attrs = ProviderApp::PackageParams.create(params, kind: current_provider.kind)
      fit   = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs)
      pkg   = current_provider.provider_packages.create!(attrs)
      render_success({ package: ProviderApp::PackageJson.call(pkg, fit: fit) }, status: :created)
    end

    def update
      authorize!("packages.manage")
      pkg   = find_package!
      attrs = ProviderApp::PackageParams.create(params, kind: current_provider.kind)
      fit   = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs, package: pkg)
      pkg.update!(attrs)
      render_success({ package: ProviderApp::PackageJson.call(pkg, fit: fit) })
    end

    def destroy
      authorize!("packages.manage")
      pkg = find_package!
      pkg.update!(archived_at: Time.current)
      render_success({})
    end

    private

    def find_package!
      current_provider.provider_packages.find_by(id: params[:id]) ||
        raise(ApiError.new(404, "not found"))
    end
  end
end
