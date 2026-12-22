# Locks: none of its own. The place changes only if its version (xmin) is the one read; the weekly times and sessions are
# saved by WeeklyTimesWriter, which locks only the sessions it changes, in id order. Approved by the project owner 2026-12-22
# (docs/superpowers/plans/2026-12-22-step-14-part-3.md, E3).
module ProviderApp
  # Saves a change of the session types a place offers: the place's list, then its weekly times and sessions, in one transaction.
  class PlaceAudienceWriter
    Changed = WeeklyTimesWriter::Changed

    # `place`: { id:, version:, audiences:, audience:, now: }, nil when the list stays as it is. `rows`: WeeklyTimesMapper's,
    # nil when nothing is rewritten. `last_look`: { provider_id:, audiences:, loaded_ids:, now: } when sessions were rewritten.
    def self.save!(place:, rows:, last_look: nil)
      ActiveRecord::Base.transaction do
        change_place(place) if place
        WeeklyTimesWriter.save!(rows) if rows
        raise Changed if last_look && unseen_session?(**last_look)
      end
    end

    # A coming session of a type no longer offered that we never read: made meanwhile (a one-off by the coach), so read again.
    def self.unseen_session?(provider_id:, audiences:, loaded_ids:, now:)
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, { provider_id: provider_id, now: now, audiences: "{#{audiences.join(",")}}", loaded: "{#{loaded_ids.join(",")}}" } ])
        SELECT EXISTS (SELECT 1 FROM session_slots WHERE provider_id = :provider_id AND starts_at >= :now
                       AND audience <> ALL (CAST(:audiences AS text[])) AND id <> ALL (CAST(:loaded AS uuid[])))
      SQL
      ActiveRecord::Base.lease_connection.select_value(statement)
    end
    private_class_method :unseen_session?

    def self.change_place(place)
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, place.merge(audiences: "{#{place[:audiences].join(",")}}") ])
        UPDATE providers SET audiences = CAST(:audiences AS text[]), audience = :audience, updated_at = :now
        WHERE id = :id AND xmin::text = :version
      SQL
      # `update`, not `exec_update`: it also empties the query cache, so the place read again after the save is the new one.
      raise Changed unless ActiveRecord::Base.lease_connection.update(statement, "Place audience") == 1
    end
    private_class_method :change_place
  end
end
