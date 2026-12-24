module ProviderApp
  # C (open times, Task 4), as coaches_api src/training/reopen.ts: a session of an open weekly time (its time allows more than
  # one kind or audience) whose last booking leaves opens again: kind, audience and decided_at back to NULL and capacity 0, in the
  # same UPDATE that gives the seat back. Sessions of a fixed time, sessions without a weekly time, and cancelled or finished ones
  # never reopen. The weekly time is read by its primary key (availability_rules_pkey) inside the statement: no new query, no
  # lock beyond the session row the UPDATE takes.
  #
  # Used inside the Rails seat decrements: Admin::SubscriptionCancellation.free, ReplacementWriter#change_orig (a move accepted
  # elsewhere) and SessionChangeWriter#change_session (people who don't come along when a session moves).
  # Temporary (docs/temporary-code-to-remove.md, C row): empty until migration 0134 is in (OpenTimes.ready?).
  module Reopen
    # The SET items to add after `booked_count = <left>` in an UPDATE of session_slots named `table` ("session_slots" or an
    # alias): `left` is the new booked_count, the same SQL expression. Starts with a comma; "" without migration 0134. Every
    # item reads the row as it was before the UPDATE, as PostgreSQL does for all SET items.
    def self.set_sql(table, left)
      return "" unless OpenTimes.ready?

      <<~SQL.squish.prepend(", ")
        (kind, audience, decided_at, capacity) = (
          SELECT CASE WHEN o.reopen THEN NULL ELSE #{table}.kind END, CASE WHEN o.reopen THEN NULL ELSE #{table}.audience END,
                 CASE WHEN o.reopen THEN NULL ELSE #{table}.decided_at END, CASE WHEN o.reopen THEN 0 ELSE #{table}.capacity END
          FROM (SELECT (#{left}) = 0 AND #{table}.status = 'open' AND EXISTS (
            SELECT 1 FROM availability_rules r
            WHERE r.id = #{table}.rule_id AND (cardinality(r.kinds) > 1 OR cardinality(r.audiences) > 1)) AS reopen) o)
      SQL
    end
  end
end
