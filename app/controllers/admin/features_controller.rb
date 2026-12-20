module Admin
  # What clients and new coaches see in the apps: one switch per feature. Nothing is deleted when one is off.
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
  end
end
