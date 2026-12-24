module Admin
  # An admin adds, edits and archives the packages of a private coach or academy. Every data rule
  # lives in ProviderApp::PackageParams; this controller converts the form (EGP, text numbers) into
  # its camelCase hash and turns its ApiErrors into form errors.
  class ProviderPackagesController < BaseController
    include Admin::FormNumbers

    INVALID = "Check the values: name 1-100 characters, sessions 1 or more, private party size 1-3, " \
              "duration 1-3660 days, price above EGP 0.".freeze

    FIELD_ERRORS = {
      name: "The package name must be 1-100 characters.",
      sessions: "Sessions must be a whole number from 1 to #{ProviderApp::PackageParams::SESSIONS_MAX}.",
      booking_type: "Choose group or private.",
      party_size: "A private package is for 1, 2 or 3 people.",
      duration: "Duration must be 1-#{ProviderApp::PackageParams::DURATION_MAX} days.",
      sport: "Choose a sport from the list.",
      price: "Price must be between EGP 0.01 and EGP 1,000,000."
    }.freeze

    SPORT_ERRORS = { "sport required" => "Choose the sport of this package: it books only that sport.",
                     "sport not taught" => "Nobody here teaches that sport." }.freeze

    SUBSCRIBERS = "This package has active subscribers, so its type can't change. Archive it and add a new one.".freeze

    # Packages per branch (M4): ProviderApp::PackageParams.branch_id and PackageBranchLock's refusals, as form errors.
    BRANCH_ERRORS = { "invalid branch" => "Choose one of the open branches.", "not found" => "Choose one of the open branches.",
                      "The branch can't change after a sale." => "This package has sales, so its branch can't change." }.freeze

    before_action :load_provider
    before_action :load_package, only: %i[edit update archive]

    def new
      @package = @provider.provider_packages.new
      @form = { booking_type: "group" }
      # "Add package for <branch>" on the Packages tab: that branch chosen, if it is one of the open branches.
      @form[:branch_id] = params[:branch] if @provider.packages_by == "branch" && @provider.branches.active.exists?(id: params[:branch].to_s[/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/])
    end

    # Lock L1 (approved 2026-12-24, M4-Q2): the branch is settled and the package saved under the provider row FOR SHARE.
    def create
      attrs = parse_form
      fit = ProviderApp::PackageBranchLock.locked(@provider) do |packages_by|
        attrs = attrs.merge(branch_id: branch_for(packages_by))
        fit = ProviderApp::PackageFit.check!(provider: @provider, attrs: attrs)
        @provider.provider_packages.create!(attrs)
        fit
      end
      redirect_to admin_provider_tab_path(@provider, "packages"), notice: "Package added.#{fit_note(fit, attrs)}"
    rescue ApiError => e
      @package = @provider.provider_packages.new
      e.status == 422 ? render_not_fitting(:new, e) : render_invalid(:new, e)
    rescue ActiveModel::RangeError
      @package = @provider.provider_packages.new
      render_invalid(:new)
    end

    def edit
      pk = @package
      @form = { name: pk.name, session_count: pk.session_count, booking_type: pk.booking_type,
                party_size: pk.party_size, duration_days: pk.duration_days,
                sport: pk.sport_key, price_egp: piastres_to_egp(pk.price_piastres), branch_id: pk.branch_id }
    end

    def update
      attrs = parse_form
      if attrs[:booking_type] != @package.booking_type && active_subscribers?
        @error = SUBSCRIBERS
        @form = form_params.to_h.symbolize_keys
        return render(:edit, status: :unprocessable_entity)
      end
      fit = ProviderApp::PackageBranchLock.locked(@provider) do |packages_by|
        attrs = attrs.merge(branch_id: branch_for(packages_by, current: @package.branch_id))
        ProviderApp::PackageBranchLock.sold_branch_fixed!(@package, attrs[:branch_id])
        fit = ProviderApp::PackageFit.check!(provider: @provider, attrs: attrs, package: @package)
        @package.update!(attrs)
        fit
      end
      redirect_to admin_provider_tab_path(@provider, "packages"), notice: "Package saved.#{fit_note(fit, attrs)}"
    rescue ApiError => e
      e.status == 422 ? render_not_fitting(:edit, e) : render_invalid(:edit, e)
    rescue ActiveModel::RangeError
      render_invalid(:edit)
    end

    def archive
      @package.update!(archived_at: Time.current)
      redirect_to admin_provider_tab_path(@provider, "packages"), notice: "Package archived."
    end

    private

    def active_subscribers?
      Subscription.where(provider_package_id: @package.id, status: "active").not_over.exists?
    end

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(@provider, "packages"), alert: e.message
    end

    def load_package
      @package = @provider.provider_packages.active.find_by(id: params[:id])
      redirect_to admin_provider_tab_path(@provider, "packages"), alert: "Package not found." unless @package
    end

    def form_params
      raw = params[:package]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:name, :session_count, :booking_type, :party_size, :duration_days, :price_egp, :sport, :branch_id)
    end

    # The coach app's rule for the package's branch; `packages_by` is read under the lock. Gyms never get here.
    def branch_for(packages_by, current: nil)
      ProviderApp::PackageParams.branch_id({ branchId: form_params[:branch_id].presence }, provider: @provider, packages_by: packages_by, current: current)
    end

    def limits(branches)
      branches.map { "#{_1[:branchName]}: at most #{_1[:maxSessions]}" }.join("; ")
    end

    # What the admin should know after a package that is saved but not bookable everywhere.
    def fit_note(fit, attrs)
      case fit&.status
      when :no_times
        " There are no #{attrs[:booking_type]} times yet, so clients can't book it until you add some."
      when :partial
        " It won't fit at #{limits(fit.branches.reject { _1[:fits] })} sessions in #{attrs[:duration_days]} days."
      end
    end

    def render_not_fitting(template, error)
      @form = form_params.to_h.symbolize_keys
      branches = error.extra[:fit]
      help = if branches.any? { _1[:maxSessionsLongest] >= integer(@form[:session_count]) }
        "Use fewer sessions, a longer duration, or add weekly times."
      else
        "Use fewer sessions or add weekly times. Clients can book up to 8 weeks ahead, so a longer package won't help."
      end
      @error = "#{@form[:session_count]} sessions don't fit in #{@form[:duration_days]} days at any branch " \
               "(#{limits(branches)}). #{help}"
      render template, status: :unprocessable_entity
    end

    def render_invalid(template, error = nil)
      @form = form_params.to_h.symbolize_keys
      @error = SPORT_ERRORS[error&.message] || BRANCH_ERRORS[error&.message] || FIELD_ERRORS.fetch(error&.field, INVALID)
      render template, status: :unprocessable_entity
    end

    # Runs the app's PackageParams validation. Party size only applies to private bookings.
    def parse_form
      p = form_params
      private_booking = p[:booking_type] == "private"
      hash = {
        name: p[:name].to_s,
        sessionCount: integer(p[:session_count]),
        bookingType: p[:booking_type].to_s,
        partySize: private_booking ? integer(p[:party_size]) : nil,
        durationDays: integer(p[:duration_days]),
        sport: p[:sport].presence,
        pricePiastres: egp_to_piastres(p[:price_egp])
      }
      attrs = ProviderApp::PackageParams.create(hash.with_indifferent_access, kind: @provider.kind)
      ProviderApp::SessionSport.package_attrs(@provider, attrs, package: @package)
    end
  end
end
