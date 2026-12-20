module ProviderApp
  # When a coach is free for a session. Taken: any group, and a private session somebody holds (booked or
  # being paid for). An empty private time of the weekly schedule is free, and is used up by the session that
  # takes the hour; a closed one nobody is left in is as good as gone. Gyms keep their rule: every open session takes its hour. A NULL coach is the owner.
  module CoachCalendar
    module_function

    # The coach's other open sessions.
    def slots(provider, coach_id, except:)
      owner_id = provider.gym_users.find_by(is_owner: true)&.id
      ids = coach_id.nil? || coach_id == owner_id ? [ nil, owner_id ].uniq : coach_id
      SessionSlot.standing.where(provider_id: provider.id, status: "open", coach_id: ids).where.not(id: except.id)
    end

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
