module ProviderApp
  # C: an emptied session of an open weekly time made undecided again, as the row ReopenSessionWriter saves: no kind, no audience,
  # no decision and no seats until its next booking decides it.
  module ReopenSessionMapper
    # `loaded`: from ReopenSessionContext (its id and the version it was read at).
    def self.call(loaded, now:)
      { id: loaded.id, version: loaded.version, kind: nil, audience: nil, decided_at: nil, capacity: 0, updated_at: now }
    end
  end
end
