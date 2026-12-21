module Admin
  # What clients and new coaches see in the apps: one switch per feature. Nothing is
  # deleted when one is off.
  class FeaturesController < BaseController
    def index
      @features = AppFeature.includes(:updated_by_admin).index_by(&:key)
    end

    def update
      input = FeatureInputValidator.call!(params)
      FeatureWriter.save!(key: input.key, enabled: input.enabled, admin_id: current_admin.id)
      redirect_to admin_features_path, notice: "#{helpers.feature_name(input.key)} switched #{input.enabled ? "on" : "off"}. The apps follow within a minute."
    rescue ApiError => error
      head error.status
    end

    def update_sport
      input = SportSwitchInputValidator.call!(params)
      raise ApiError.new(404, "sport not found") unless SportSwitchWriter.save!(sport: input.sport, shown: input.shown, admin_id: current_admin.id)
      redirect_to sport_return_to,
                  notice: "#{helpers.sport_name(input.sport)} #{input.shown ? "shown to" : "hidden from"} clients. The app follows within a minute."
    rescue ApiError => error
      head error.status
    end

    # Pages that send a sport's Hide/Show here.
    SPORT_PAGES = %r{\A/admin/sports(/[a-z][a-z0-9_]{1,39})?\z}

    private

    # Back to the Sports list or a sport's page when the click came from there; never to any other address.
    def sport_return_to
      back = params[:return_to]
      back.is_a?(String) && back.match?(SPORT_PAGES) ? back : admin_features_path
    end
  end
end
