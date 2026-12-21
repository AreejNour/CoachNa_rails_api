# Query shape: one transaction with 2 statements, the sport (its position read in the same statement) and all its documents in
# one. Approved 2026-12-22 (S2).
# Locks: none. Approved 2026-12-22 (S2). Two admins adding the same key at once: the unique key refuses the second (Taken). Two
# sports added at once may share a position; Sport.ordered then orders them by name.
# Query shape (edit): 1 statement, UPDATE sports ... WHERE id = :id AND xmin = the version read. Approved 2026-12-22 (S3).
# Locks: none for an edit either. Approved 2026-12-22 (S3). If the row changed since the page read it, nothing is saved and the
# admin is told to open it again.
# Accepted risk (S2): only the key has a unique index. Two admins adding the same English or Arabic name with different keys
# (e.g. "Padel" and "Padel 2" both named البادل) at the same moment can both succeed; the rules validator only sees what was
# saved before it read. Renames are covered the same way: no unique index on names, so two admins renaming two sports to the
# same name at the same moment could both succeed.
module Admin
  # Saves a new sport, or an edited one.
  class SportWriter
    # Another sport has this key already.
    Taken = Class.new(StandardError)

    COLUMNS = %i[id key name_en name_ar icon shown updated_by_admin_id created_at updated_at].freeze
    INSERT_SQL = <<~SQL.freeze
      INSERT INTO sports (#{COLUMNS.join(", ")}, position)
      VALUES (#{COLUMNS.map { ":#{_1}" }.join(", ")}, (SELECT coalesce(max(position), 0) + 1 FROM sports))
      RETURNING *
    SQL

    # `rows`: from SportMapper.new_rows. The Sport as saved.
    def self.add!(rows)
      ActiveRecord::Base.transaction do
        saved = ActiveRecord::Base.lease_connection.select_one(ActiveRecord::Base.sanitize_sql_array([ INSERT_SQL, rows[:sport].slice(*COLUMNS) ]), "SportWriter")
        SportDocument.insert_all!(rows[:documents]) if rows[:documents].any?
        Sport.instantiate(saved)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Taken
    end

    # `columns`: from SportMapper.edited. `xmin`: the row's version when the page read it. False when the row changed since (or
    # is gone): nothing is saved.
    def self.edit!(id, xmin, columns)
      Sport.where(id: id).where("xmin::text = ?", xmin.to_s).update_all(columns) == 1
    end
  end
end
