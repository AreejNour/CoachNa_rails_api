# How changing who a place is for worked before it moved to the layers (ProviderApp::ChangePlaceAudienceOrchestrator, 2026-12-22),
# word for word: kept only to compare the two (test/orchestrators/provider_app/change_place_audience_orchestrator_test.rb).
module OldPlaceAudience
  module_function

  # Rules and upcoming unbooked slots of a type no longer offered move to the first one that is. Booked and held
  # sessions keep their type, clients and seats and take nobody new; past ones are never touched. Adding types
  # rewrites nothing.
  def set!(provider, value)
    list = ProviderApp::ProviderAudience.parse(value)

    Provider.transaction do
      provider.update!(audiences: list)
      if list.size < Provider::AUDIENCES.size
        ProviderApp::SlotGenerator.lock_upcoming!(provider)
        move_removed!(provider)
        close_held_mismatches!(provider)
      end
    end
    provider
  end

  def move_removed!(provider)
    provider.availability_rules.where.not(audience: provider.audiences).order(:id).each do |rule|
      ProviderApp::SlotGenerator.lock_rule!(rule)
      ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
      rule.update!(audience: provider.audiences.first)
      ProviderApp::SlotGenerator.settle_kept!(rule)
      ProviderApp::SlotGenerator.materialize_rule(rule)
    end
    # One-off, moved and handed-over slots.
    provider.session_slots.where(booked_count: 0).where.not(audience: provider.audiences)
            .where("starts_at > ?", Time.current)
            .update_all(audience: provider.audiences.first, updated_at: Time.current)
  end

  # `closed_at`, not fewer seats: a seat that frees up later must not be sold again either.
  def close_held_mismatches!(provider)
    ProviderApp::SlotGenerator.retire!(provider.session_slots.upcoming.open.held.where.not(audience: provider.audiences))
  end
end
