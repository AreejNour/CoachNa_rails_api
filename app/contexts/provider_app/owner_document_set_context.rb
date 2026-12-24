# Query shape: one query, no lock (A3 Task 2; read before A1's versioned switch, which the owner's later upload can't undo).
# Approved 2026-12-23.
module ProviderApp
  # A3 (A1's hand-off): the sports whose per-coach set the academy's owner has not uploaded. While coaches are hidden the
  # owner is the only holder, so coaches may be hidden only when this is empty, and while hidden a sport is added only with
  # the owner's set. Uploaded = a file that is not rejected (waiting or approved; an approved file with a newer rejected one
  # counts). A removed or rejected owner holds nothing.
  module OwnerDocumentSetContext
    SQL = <<~SQL.freeze
      SELECT s.* FROM sports s
      WHERE CASE WHEN CAST(:ids AS uuid[]) IS NULL
                 THEN s.id IN (SELECT ps.sport_id FROM provider_sports ps WHERE ps.provider_id = :provider)
                 ELSE s.id = ANY (CAST(:ids AS uuid[])) END
        AND EXISTS (
          SELECT 1 FROM sport_documents d
          WHERE d.sport_id = s.id AND d.archived_at IS NULL AND d.from_academy_coach
            AND NOT EXISTS (
              SELECT 1 FROM gym_users o
              JOIN sport_document_files f ON f.gym_user_id = o.id AND f.provider_id = o.provider_id
              WHERE o.provider_id = :provider AND o.is_owner AND o.status <> 'removed' AND o.approval_status <> 'rejected'
                AND f.sport_document_id = d.id AND f.status <> 'rejected'))
      ORDER BY s.position
    SQL

    # Array<Sport>, in position order. `sport_ids` nil = the academy's list (provider_sports).
    def self.missing_sports(provider_id:, sport_ids: nil)
      ids = sport_ids && "{#{sport_ids.compact.join(',')}}"
      Sport.find_by_sql([ SQL, { provider: provider_id, ids: ids } ])
    end

    # Owner's decision 2026-12-23: coaches may be hidden only while the owner coaches. One query (by provider_id).
    def self.owner_coaches?(provider_id:) = GymUser.owner.current.where(provider_id: provider_id).pick(:coaches) == true
  end
end
