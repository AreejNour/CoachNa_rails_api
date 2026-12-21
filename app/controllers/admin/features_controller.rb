module Admin
  # What clients and new coaches see in the apps: one switch per feature, and one per sport (clients only). Nothing is
  # deleted when one is off.
  class FeaturesController < BaseController
    def index
      @features = AppFeature.includes(:updated_by_admin).index_by(&:key)
      @sports = Sport.ordered.includes(:updated_by_admin).to_a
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
      redirect_to admin_features_path,
                  notice: "#{helpers.sport_name(input.sport)} #{input.shown ? "shown to" : "hidden from"} clients. The app follows within a minute."
    rescue ApiError => error
      head error.status
    end
  end
end
