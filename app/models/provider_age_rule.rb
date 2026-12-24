# B: an age range of children a private coach or academy takes, and what that range may book (private, group, with adults),
# for all sports (sport_id nil) or one sport. Table from Node migration b_age_rules (pending). Saved only as a whole list by
# ProviderApp::SaveAgeRulesOrchestrator; checked by ProviderApp::AgeRules.
class ProviderAgeRule < ApplicationRecord
  belongs_to :provider
  belongs_to :sport, optional: true

  AGES = (1..17)
end
