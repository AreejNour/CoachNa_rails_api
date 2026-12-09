module Admin
  # An admin adds, edits and archives the packages of a private coach or academy. Every data rule
  # lives in ProviderApp::PackageParams; this controller converts the form (EGP, text numbers) into
  # its camelCase hash and turns its ApiErrors into form errors.
  class ProviderPackagesController < BaseController
    include Admin::FormNumbers

    INVALID = "Check the values: name 1-100 characters, sessions 1 or more, private party size 1-3, " \
              "duration 1-3660 days, price above EGP 0.".freeze

    SUBSCRIBERS = "This package has active subscribers, so its type can't change. Archive it and add a new one.".freeze

    before_action :load_provider
    before_action :load_package, only: %i[edit update archive]

    def new
      @package = @provider.provider_packages.new
      @form = { booking_type: "group" }
    end

    def create
      @provider.provider_packages.create!(parse_form)
      redirect_to admin_provider_path(@provider), notice: "Package added."
    rescue ApiError, ActiveModel::RangeError
      @package = @provider.provider_packages.new
      render_invalid(:new)
    end

    def edit
      pk = @package
      @form = { name: pk.name, session_count: pk.session_count, booking_type: pk.booking_type,
                party_size: pk.party_size, duration_days: pk.duration_days,
                price_egp: piastres_to_egp(pk.price_piastres) }
    end

    def update
      attrs = parse_form
      if attrs[:booking_type] != @package.booking_type && active_subscribers?
        @error = SUBSCRIBERS
        @form = form_params.to_h.symbolize_keys
        return render(:edit, status: :unprocessable_entity)
      end
      @package.update!(attrs)
      redirect_to admin_provider_path(@provider), notice: "Package saved."
    rescue ApiError, ActiveModel::RangeError
      render_invalid(:edit)
    end

    def archive
      @package.update!(archived_at: Time.current)
      redirect_to admin_provider_path(@provider), notice: "Package archived."
    end

    private

    def active_subscribers?
      Subscription.where(provider_package_id: @package.id, status: "active").exists?
    end

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    def load_package
      @package = @provider.provider_packages.active.find_by(id: params[:id])
      redirect_to admin_provider_path(@provider), alert: "Package not found." unless @package
    end

    def form_params
      raw = params[:package]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:name, :session_count, :booking_type, :party_size, :duration_days, :price_egp)
    end

    def render_invalid(template)
      @form = form_params.to_h.symbolize_keys
      @error = INVALID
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
        pricePiastres: egp_to_piastres(p[:price_egp])
      }
      ProviderApp::PackageParams.create(hash.with_indifferent_access, kind: @provider.kind)
    end
  end
end
