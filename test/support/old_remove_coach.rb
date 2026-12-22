# How removing an academy coach worked before it moved to the layers (ProviderApp::RemoveCoachOrchestrator, 2026-12-22), word for
# word: kept only to compare the two (test/orchestrators/provider_app/remove_coach_orchestrator_test.rb).
module OldRemoveCoach
  module_function

  def remove!(provider, coach)
    raise ApiError.new(409, "cannot remove the owner") if coach.is_owner

    booked = booked_upcoming_count(provider, coach)
    raise ApiError.new(409, "coach has booked sessions", count: booked) if booked.positive?

    # Refused (409 "sport in use") when clients would be left with a sport nobody here teaches. The coach's own
    # sessions are closed by the removal (stop_future_sessions), so they don't count.
    ProviderApp::SessionSport.changing!(provider, leaving: coach.id) do
      coach.update!(status: "removed")
      coach.sport_ids = []
      ProviderApp::RefreshTokens.revoke_all(coach.id)
      stop_future_sessions(provider, coach)
    end
    nil
  end


  # A removed coach runs no more sessions: their weekly rules stop publishing and their future
  # unbooked open slots go. Booked ones stay for the owner to sort out with the client, and take nobody new.
  def stop_future_sessions(provider, coach)
    ProviderApp::SlotGenerator.lock_upcoming!(provider)
    rules = provider.availability_rules.where(coach_id: coach.id)
    # Slots moved or handed to another coach stay (they are not this coach's any more); the removed
    # coach's own moved/changed empty slots go with the delete below.
    ProviderApp::SlotGenerator.stop!(rules, keep_moved: true)
    left = provider.session_slots.upcoming.open.where(coach_id: coach.id)
    # Dates of a colleague's weekly time they were given: cancelled in their place, or they would be added again.
    left.where(booked_count: 0, rule_id: provider.availability_rules.where(published: true).select(:id)).where.not(id: left.held.select(:id))
        .update_all(status: "cancelled", cancelled_at: Time.current, updated_at: Time.current)
    left.never_booked.where(booked_count: 0).delete_all
    ProviderApp::SlotGenerator.retire!(left) unless provider.kind == "gym"
  end

  def booked_upcoming_count(provider, coach) = ProviderApp::AcademyCoaches.booked_upcoming_slots(provider, coach).count
end
