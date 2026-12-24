# A3 (docs/superpowers/plans/2026-12-22-a3-approval-without-documents.md): the academy's set of a sport, worked out from
# scratch with option A's body ("members first", Task 0), as plain SQL. The comparison tests check the saved mark
# (provider_sports.documents_approved) and coach_takes_clients against it, so they never trust the functions under test.
module DocumentsMark
  # Option A's answer for one (academy, sport), as an SQL expression over `%{provider}` and `%{sport}`.
  REFERENCE = <<~SQL.freeze
    EXISTS (
      SELECT 1 FROM providers p
      WHERE p.id = %{provider} AND p.kind = 'academy'
        AND EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = %{sport} AND d.archived_at IS NULL AND d.from_academy_coach)
        AND EXISTS (
          SELECT 1 FROM gym_users h
          WHERE h.provider_id = p.id AND h.status <> 'removed' AND h.approval_status <> 'rejected'
            AND CASE WHEN p.show_coaches
                     THEN h.coaches AND EXISTS (SELECT 1 FROM coach_sports cs WHERE cs.gym_user_id = h.id AND cs.sport_id = %{sport})
                     ELSE h.is_owner AND EXISTS (SELECT 1 FROM provider_sports ps WHERE ps.provider_id = p.id AND ps.sport_id = %{sport}) END
            AND NOT EXISTS (
              SELECT 1 FROM sport_documents d
              WHERE d.sport_id = %{sport} AND d.archived_at IS NULL AND d.from_academy_coach
                AND NOT EXISTS (SELECT 1 FROM sport_document_files f
                                WHERE f.provider_id = p.id AND f.gym_user_id = h.id AND f.sport_document_id = d.id AND f.status = 'approved'))))
  SQL
  REFERENCE_SQL = "SELECT #{format(REFERENCE, provider: ':provider', sport: ':sport')}".freeze

  # Option A for one academy and sport: the sport has a set and some holder has an approved file of every one of its
  # documents (a sport without a set needs none: its mark stays false and coach_takes_clients checks that first).
  def academy_set_approved_a(provider_id, sport_id)
    ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ REFERENCE_SQL, { provider: provider_id, sport: sport_id } ]))
  end

  # Does the sport have a set at all (any active per-coach document)?
  def sport_has_set?(sport_id) = SportDocument.active.where(sport_id: sport_id, from_academy_coach: true).exists?

  # coach_takes_clients by option A, from scratch: the coach not removed, coaching, not rejected; the academy's sport has no
  # set or its set is approved (approval of the academy itself is checked by the callers, as today).
  def takes_clients_a(provider_id, coach_id, sport_id)
    provider = Provider.find(provider_id)
    return true unless provider.kind == "academy"

    member = GymUser.find_by(id: coach_id, provider_id: provider_id)
    return false unless member && member.status != "removed" && member.coaches && member.approval_status != "rejected"

    !sport_has_set?(sport_id) || academy_set_approved_a(provider_id, sport_id)
  end

  def documents_mark(provider_id, sport_id) = ProviderSport.where(provider_id: provider_id, sport_id: sport_id).pick(:documents_approved)

  def takes_clients_sql(provider_id, coach_id, sport_id)
    ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT coach_takes_clients(?, ?, ?)", provider_id, coach_id, sport_id ]))
  end

  # The marks of every academy row that differ from option A, as [provider_id, sport_id, mark, expected].
  def documents_mark_differences(provider_ids = nil)
    rows = ProviderSport.joins("JOIN providers p ON p.id = provider_sports.provider_id AND p.kind = 'academy'")
    rows = rows.where(provider_id: provider_ids) if provider_ids
    rows.pluck(:provider_id, :sport_id, :documents_approved).filter_map do |provider_id, sport_id, mark|
      expected = academy_set_approved_a(provider_id, sport_id)
      [ provider_id, sport_id, mark, expected ] if mark != expected
    end
  end

  SWIM_CARDS = [ "Lifeguard card", "Swim instructor card" ].freeze

  # Both swimming cards for a member, in this state.
  def swim_set!(member, status = "approved")
    SportDocument.active.where(sport_id: TestSportIds.of("swimming"), name_en: SWIM_CARDS).order(:name_en).map do |document|
      SportDocumentFile.create!(sport_document: document, provider_id: member.provider_id, gym_user: member, file_key: "test/#{SecureRandom.uuid}.jpg",
                                file_mime: "image/jpeg", status: status)
    end
  end

  def refresh_mark!(provider_id) = ActiveRecord::Base.transaction { ProviderApp::DocumentsMark.refresh!(provider_id: provider_id) }

  # Only `holder` keeps their swimming files at the academy; the mark is refreshed.
  def only_holder!(provider, holder)
    SportDocumentFile.where(provider_id: provider.id).where.not(gym_user_id: holder.id).delete_all
    refresh_mark!(provider.id)
  end

  def swim_mark(provider) = documents_mark(provider.id, TestSportIds.of("swimming"))

  # Every academy row (of these places, not deleted) whose mark differs from option A: [provider_id, sport_id, mark]. One query.
  def mark_differences_sql(provider_ids)
    rows = ActiveRecord::Base.connection.select_rows(ActiveRecord::Base.sanitize_sql([ <<~SQL, { ids: "{#{provider_ids.join(',')}}" } ]))
      SELECT ps.provider_id, ps.sport_id, ps.documents_approved FROM provider_sports ps
      JOIN providers pl ON pl.id = ps.provider_id AND pl.kind = 'academy' AND pl.status <> 'deleted'
      WHERE ps.provider_id = ANY (CAST(:ids AS uuid[]))
        AND ps.documents_approved IS DISTINCT FROM (#{format(REFERENCE, provider: 'ps.provider_id', sport: 'ps.sport_id')})
    SQL
    rows
  end

  # Every (academy member, sport of the academy's list) of these places, not deleted, where coach_takes_clients differs from option A. One query.
  def takes_differences_sql(provider_ids, sport_ids)
    ActiveRecord::Base.connection.select_rows(ActiveRecord::Base.sanitize_sql([ <<~SQL, { ids: "{#{provider_ids.join(',')}}", sports: "{#{sport_ids.join(',')}}" } ]))
      SELECT m.provider_id, m.id, s.id FROM gym_users m
      JOIN providers pl ON pl.id = m.provider_id AND pl.kind = 'academy' AND pl.status <> 'deleted'
      CROSS JOIN sports s
      WHERE m.provider_id = ANY (CAST(:ids AS uuid[])) AND s.id = ANY (CAST(:sports AS uuid[]))
        AND EXISTS (SELECT 1 FROM provider_sports x WHERE x.provider_id = m.provider_id AND x.sport_id = s.id) -- no row = closed
        AND coach_takes_clients(m.provider_id, m.id, s.id) IS DISTINCT FROM (
          m.status <> 'removed' AND m.coaches AND m.approval_status <> 'rejected'
          AND (NOT EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = s.id AND d.archived_at IS NULL AND d.from_academy_coach)
               OR #{format(REFERENCE, provider: 'm.provider_id', sport: 's.id')}))
    SQL
  end
end
