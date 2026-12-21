# A sport a private coach (exactly one) or an academy (its list) teaches. Table from Node migration 0116.
class ProviderSport < ApplicationRecord
  self.primary_key = %i[provider_id sport_id]

  belongs_to :provider
  belongs_to :sport
end
