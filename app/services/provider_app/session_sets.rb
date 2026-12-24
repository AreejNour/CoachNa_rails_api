module ProviderApp
  # Sessions at once, each set on its own (docs/superpowers/plans/2026-12-24-sessions-at-once-sets.md): each session of a time is
  # its own weekly time, and the rows of one time share `set_id` (keyed together with `branch_id`), in the order `set_place`.
  module SessionSets
    # A row's set id and place: nil for a time with one session (or a row loaded without those columns).
    def self.of(row) = row.has_attribute?(:set_id) ? [ row.set_id, row.set_place ] : [ nil, nil ]
  end
end
