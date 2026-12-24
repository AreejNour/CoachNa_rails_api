module ProviderApp
  # When a coach is free for a session. Taken: any group, and a private session somebody holds (booked or
  # being paid for). An empty private time of the weekly schedule is free, and is used up by the session that
  # takes the hour; a closed one nobody is left in is as good as gone. Gyms keep their rule: every open session takes its hour. A NULL coach is the owner, except
  # at an academy (A4): there it is nobody yet (the academy will choose), on no calendar; the owner's own carry the owner's id.
  module CoachCalendar
    module_function

    # The coach's other open sessions.
    def slots(provider, coach_id, except:)
      if provider.kind == "academy"
        return SessionSlot.none if coach_id.nil?

        ids = coach_id
      else
        owner_id = provider.gym_users.find_by(is_owner: true)&.id
        ids = coach_id.nil? || coach_id == owner_id ? [ nil, owner_id ].uniq : coach_id
      end
      found = SessionSlot.standing.where(provider_id: provider.id, status: "open", coach_id: ids).where.not(id: except.id)
      # C: the other sessions of the same weekly time and start run at once by design (`at_once`), never a clash. Before migration
      # 0134 there are none (one session per weekly time and start), so this keeps today's answers.
      return found if except.rule_id.nil?

      found.where("session_slots.rule_id IS DISTINCT FROM ? OR session_slots.starts_at <> ?", except.rule_id, except.starts_at)
    end

    # C: an undecided session (kind NULL, nobody in it) is free, as an empty private time: `kind = 'group'` is not true for it.
    def taken(provider, coach_id, except:)
      open = slots(provider, coach_id, except: except)
      provider.kind == "gym" ? open : open.where("session_slots.kind = 'group' OR session_slots.booked_count > 0")
    end

    def overlapping(scope, starts_at, ends_at) = scope.where("session_slots.starts_at < ? AND session_slots.ends_at > ?", ends_at, starts_at)

    def clash(provider, coach_id, starts_at, ends_at, except:)
      overlapping(taken(provider, coach_id, except: except), starts_at, ends_at).includes(:branch).order(:starts_at, :id).first
    end
  end
end
