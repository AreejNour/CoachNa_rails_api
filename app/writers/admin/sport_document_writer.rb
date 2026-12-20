# Locks: none. Two clicks at once add one document: its name is unique in the database. Of two admins editing, the last one wins.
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
        end
      rescue ActiveRecord::RecordNotUnique
        raise Taken
      end

      # Both false when the document was removed meanwhile.
      def edit!(id, columns)
        SportDocument.active.where(id: id).update_all(columns) == 1
      rescue ActiveRecord::RecordNotUnique
        raise Taken
      end

      # Not asked for any more; the files already sent are kept.
      def remove!(id, now:) = SportDocument.active.where(id: id).update_all(archived_at: now, updated_at: now) == 1
    end
  end
end
