module Admin
  # A new sport and its documents as rows, or an edited sport's columns. A new one starts hidden; the writer puts it last. Runs
  # no query.
  class SportMapper
    def self.new_rows(input, admin_id:, now:)
      sport = { id: SecureRandom.uuid, key: input.key, name_en: input.name_en, name_ar: input.name_ar, icon: input.icon, shown: false,
                updated_by_admin_id: admin_id, created_at: now, updated_at: now }
      documents = input.documents.map { { id: SecureRandom.uuid, sport_id: sport[:id], **_1.to_h, created_at: now, updated_at: now } }
      { sport: sport, documents: documents }
    end

    # `input`: from SportInputValidator.edit!. The key, position and shown are not touched.
    def self.edited(input, admin_id:, now:)
      { name_en: input.name_en, name_ar: input.name_ar, icon: input.icon, updated_by_admin_id: admin_id, updated_at: now }
    end
  end
end
