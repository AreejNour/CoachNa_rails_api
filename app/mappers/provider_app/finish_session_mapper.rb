module ProviderApp
  # A session marked finished, as rows with the tables' own columns.
  class FinishSessionMapper
    # `session`: its id, the version it was read at and its new values. `notifications` (none), `messages`: for CoachApp::Outbox.save_all!.
    Rows = Data.define(:now, :session, :notifications, :messages)

    # `finish`: a FinishSessionDto. `planned`: from SessionFinishService#plan.
    def self.call(finish, planned)
      now = finish.now
      # One notify request per client asked; each a moment after the one before, so they keep their order.
      messages = planned.notices.map.with_index { |request, i| Notify.row(**request, at: now + Rational(i, 1_000_000)) }
      Rows.new(now: now, session: { id: finish.session.id, version: finish.version, finished_at: now, finished_by: planned.by },
               notifications: [], messages: messages)
    end
  end
end
