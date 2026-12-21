module ProviderApp
  # GET /provider/sports: every sport, in position order, for the coach app to name and pick from. Hidden ones
  # (`shown: false`) are still listed: coaches can choose them, clients don't see them. One query.
  class SportListController < BaseController
    def index
      sports = Sport.ordered.pluck(:id, :key, :name_en, :name_ar, :icon, :position, :shown).map do |id, key, name_en, name_ar, icon, position, shown|
        { id: id, key: key, name_en: name_en, name_ar: name_ar, icon: icon, position: position, shown: shown }
      end
      render_success({ sports: sports })
    end
  end
end
