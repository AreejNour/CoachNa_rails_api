module Admin
  # An admin manages a coach's packages for them. Every rule (limits, ownership) lives in
  # CoachApp::Packages; this controller converts the form (EGP, one include per line), turns its
  # ApiErrors into form errors, and tells the coach once per throttle window.
  class CoachPackagesController < BaseController
    INVALID = "Check the values: name 1-80 characters, price EGP 0.01-100,000, duration 1-365 days, " \
              "1-20 includes (one per line, up to 120 characters each), description up to 2000 characters.".freeze

    before_action :load_coach
    before_action :load_package, only: %i[edit update deactivate reactivate]

    def new
      @package = CoachPackage.new(coach: @coach)
      @form = {}
    end

    def create
      save(:new) do
        CoachApp::Packages.create!(@coach, package_attributes)
      end
    end

    def edit
      @form = saved_form
    end

    def update
      save(:edit) do
        CoachApp::Packages.update_for_admin!(@coach, @package.id, package_attributes)
      end
    end

    def deactivate
      toggle("Package turned off.") { CoachApp::Packages.soft_delete!(@coach, @package.id) }
    end

    def reactivate
      toggle("Package turned on.") { CoachApp::Packages.reactivate!(@coach, @package.id) }
    end

    private

    def load_coach
      @coach = Coach.find(params[:coach_id])
    end

    def load_package
      @package = CoachApp::Packages.find_for_admin!(@coach, params[:id])
    rescue ApiError
      redirect_to packages_tab, alert: "Package not found."
    end

    def packages_tab
      admin_coach_path(@coach, tab: "packages")
    end

    def save(template)
      CoachPackage.transaction do
        yield
        Admin::CoachContentNotice.notify!(@coach, :packages)
      end
      redirect_to packages_tab, notice: "Package saved."
    rescue ApiError
      @package ||= CoachPackage.new(coach: @coach)
      @form = form_params.to_h.symbolize_keys
      @error = INVALID
      render template, status: :unprocessable_entity
    end

    def toggle(notice)
      CoachPackage.transaction do
        changed = yield
        Admin::CoachContentNotice.notify!(@coach, :packages) unless changed == false
      end
      redirect_to packages_tab, notice: notice
    rescue ApiError
      redirect_to packages_tab, alert: "Package not found."
    end

    def form_params
      (params[:package].is_a?(ActionController::Parameters) ? params[:package] : ActionController::Parameters.new).permit(:name, :description, :price_egp, :duration_days, :includes)
    end

    # The string-keyed hash CoachApp::Packages validates. Unparseable numbers are passed through
    # as text so its validation rejects them.
    def package_attributes
      p = form_params
      {
        "name" => p[:name].to_s,
        "description" => p[:description].to_s,
        "pricePiastres" => egp_to_piastres(p[:price_egp]),
        "durationDays" => integer(p[:duration_days]),
        "includes" => p[:includes].to_s.lines.map(&:strip).reject(&:empty?)
      }
    end

    def egp_to_piastres(text)
      value = BigDecimal(text.to_s.strip)
      return text.to_s unless value.finite? && value.abs <= 1_000_000

      (value * 100).round.to_i
    rescue ArgumentError, TypeError, FloatDomainError
      text.to_s
    end

    def integer(text)
      Integer(text.to_s.strip, 10)
    rescue ArgumentError
      text.to_s
    end

    def saved_form
      pk = @package
      price = pk.price_piastres
      {
        name: pk.name, description: pk.description,
        price_egp: (price % 100).zero? ? (price / 100).to_s : format("%.2f", price / 100.0),
        duration_days: pk.duration_days,
        includes: Array(pk.includes).join("\n")
      }
    end
  end
end
