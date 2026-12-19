require "support/session_list"

# Giving a session away as the routes do, for any test.
module GivesSessions
  def give_session(provider, slot, by:, to:, note: nil)
    input = ProviderApp::GiveSessionInputValidator.call!(session_id: slot.id, coach_id: to&.id, note: note)
    ProviderApp::GiveSessionOrchestrator.call(provider: provider, by: by, input: input)
  end
end

# A football group of Sara's to give to Omar, in the academy of the sessions list.
module GiveSession
  include SessionListData
  include GivesSessions

  def make_given(**attrs)
    make_academy
    @academy.update!(sports: %w[football])
    GymUser.where(provider: @academy).update_all(approval_status: "approved", coaches: true)
    @slot = session(coach: @sara, at: 3.days.from_now, kind: "group", capacity: 200, sport: "football", **attrs)
  end

  # As the Node API does: a booked or paying client also takes a seat.
  def seat(slot = @slot, **attrs)
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1")
    book(slot, **attrs)
  end

  def context(to: @omar, slot: @slot) = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: slot.id, coach_id: to&.id)
  def change(**) = ProviderApp::SessionChangeDto.new(context(**), provider: @academy, now: Time.current)

  def give(to: @omar, by: @owner, note: nil, slot: @slot) = give_session(@academy, slot, by: by, to: to, note: note)

  def assert_refused(status, message)
    error = assert_raises(ApiError) { yield }
    assert_equal [ status, message ], [ error.status, error.message ]
    error
  end
end
