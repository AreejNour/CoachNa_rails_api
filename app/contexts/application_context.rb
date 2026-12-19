# The context layer: every read a route needs, in as few statements as were agreed (CLAUDE.md). A context only reads;
# what the data means is for the DTO, the validators and the services.
class ApplicationContext
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  class << self
    private

    # The one row of a statement whose columns are JSON, by name. Never from the query cache: a save that runs again
    # must see what changed meanwhile.
    def row(sql, **binds)
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.with_connection { _1.select_one(ActiveRecord::Base.sanitize_sql_array([ sql, binds ]), "Context") }
      end.transform_values { JSON.parse(_1) }
    end

    # Every row of a statement, by column name. Never from the query cache, like `row`.
    def rows(sql, **binds)
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.with_connection { _1.select_all(ActiveRecord::Base.sanitize_sql_array([ sql, binds ]), "Context").to_a }
      end
    end

    # Rows built by to_jsonb as models, as if they had been found one by one.
    def models(model, rows) = rows.map { |columns| model.instantiate(columns.to_h { |name, value| [ name, from_json(model, name, value) ] }) }

    # What the database driver hands over for a JSON column is text.
    def from_json(model, name, value)
      !value.nil? && %i[json jsonb].include?(model.type_for_attribute(name).type) ? value.to_json : value
    end

    # An id as sent by an app; anything else finds nothing.
    def uuid(value) = (value if value.is_a?(String) && value.match?(UUID))

    # A list of ids as Postgres writes it. Never with a NULL inside: `id <> ALL('{NULL}')` matches nothing, without an error.
    def uuid_list(values) = "{#{values.filter_map { uuid(_1) }.uniq.join(",")}}"
  end
end
