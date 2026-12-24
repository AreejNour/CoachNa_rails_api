# Locks: none. Two clicks at once add one document: its name is unique in the database. Of two admins editing, the last one wins.
# Locks: also the academies' provider_sports rows of the sport (documents mark), approved 2026-12-23. A3: a per-coach document added,
# edited or removed changes every academy's set of that sport, so each save refreshes them all (no "sport opened" notices: my call).
module Admin
  # Saves the list of sport documents.
  class SportDocumentWriter
    # The sport has this name already.
    Taken = Class.new(StandardError)

    class << self
      # `notices`: the rows of everyone who hears of it (OwnerNoticeMapper), two statements however many they are.
      def add!(row, notices)
        ActiveRecord::Base.transaction do
          SportDocument.insert_all!([ row ])
          CoachApp::Outbox.save_all!(notifications: notices.notifications, messages: notices.messages)
          ProviderApp::DocumentsMark.refresh_sport!(sport_id: row[:sport_id])
        end
      rescue ActiveRecord::RecordNotUnique
        raise Taken
      end

      # Both false when the document was removed meanwhile. `sport_id`: the document's before the edit; an edit that moves it to another
      # sport (`columns[:sport_id]`) refreshes both.
      def edit!(id, columns, sport_id:)
        ActiveRecord::Base.transaction do
          next false unless SportDocument.active.where(id: id).update_all(columns) == 1

          # In id order, so two refreshes never lock in crossed order (review M2).
          [ sport_id, columns[:sport_id] ].compact.uniq.sort.each { ProviderApp::DocumentsMark.refresh_sport!(sport_id: _1) }
          true
        end
      rescue ActiveRecord::RecordNotUnique
        raise Taken
      end

      # Not asked for any more; the files already sent are kept.
      def remove!(id, sport_id:, now:)
        ActiveRecord::Base.transaction do
          next false unless SportDocument.active.where(id: id).update_all(archived_at: now, updated_at: now) == 1

          ProviderApp::DocumentsMark.refresh_sport!(sport_id: sport_id)
          true
        end
      end
    end
  end
end
