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
      fit   = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs)
      pkg   = current_provider.provider_packages.create!(attrs)
      render_success({ package: ProviderApp::PackageJson.call(pkg, provider: current_provider, fit: fit) }, status: :created)
    end

    def update
      authorize!("packages.manage")
      pkg   = find_package!
      attrs = ProviderApp::PackageParams.create(params, kind: current_provider.kind)
      attrs = ProviderApp::SessionSport.package_attrs(current_provider, attrs, package: pkg)
      fit   = ProviderApp::PackageFit.check!(provider: current_provider, attrs: attrs, package: pkg)
      pkg.update!(attrs)
      render_success({ package: ProviderApp::PackageJson.call(pkg, provider: current_provider, fit: fit) })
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
