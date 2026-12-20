# What is switched on, for the coach app's sign-up. Public: it asks before anyone has an account.
class FeaturesController < ApplicationController
  def index
    render_success({ features: AppFeature.to_h_for_apps })
  end
end
