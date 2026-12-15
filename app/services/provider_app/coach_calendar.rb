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

    # Holds the coach's calendar, then locks `slot` and everything it would run into, in id order (the order
    # clients' bookings lock slots in). Call it first in the transaction; `slot` is fresh afterwards.
    def lock!(provider, coach_id, slot, starts_at, ends_at)
      ProviderApp::SessionCreate.lock_coach!(provider, coach_id)
      ids = overlapping(slots(provider, coach_id, except: slot), starts_at, ends_at).pluck(:id)
      SessionSlot.where(id: [ slot.id, *ids ]).order(:id).lock.load
      slot.reload
    end

    # Takes the hour for `slot`, after lock!: 409 when the coach isn't free, else closes the empty private
    # times under it, so nobody can book them.
    def claim!(provider, coach_id, slot, starts_at, ends_at, now:)
      busy = clash(provider, coach_id, starts_at, ends_at, except: slot)
      raise ProviderApp::SessionReschedule.busy_error(busy) if busy

      overlapping(slots(provider, coach_id, except: slot), starts_at, ends_at)
        .update_all(status: "cancelled", cancelled_at: now, updated_at: now)
      return unless slot.rule_id

      # A weekly time has one session per start: the one that was there gives its place to this one.
      SessionSlot.where(rule_id: slot.rule_id, starts_at: starts_at).where.not(id: slot.id).update_all(rule_id: nil, updated_at: now)
    end
  end
end
