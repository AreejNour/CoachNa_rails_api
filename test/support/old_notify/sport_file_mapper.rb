# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace: OldNotify, so its OwnerNoticeMapper is the old copy.
require_relative "owner_notice_mapper"

module ProviderApp
  module OldNotify
    # A change of a coach's sport files, as rows.
    class SportFileMapper
      # `gone`, `decided`: only if still the version read. `gone_keys`: the stored files deleted after the save. `waiting_since`: nil =
      # leave it. `opened`: a sport id; the messages go out only if clients can really book this sport now; nil = always.
      Rows = Data.define(:now, :provider_id, :coach_id, :gone, :gone_keys, :added, :decided, :waiting_since, :opened, :notices)

      class << self
        # `change`: from SportDocumentService. `notices`: from CoachNoticeService. `stored`: the new file. `by`: the admin, or nil for the owner.
        def call(coach, change, notices, now:, by: nil, stored: nil)
          Rows.new(now: now, provider_id: coach.provider_id, coach_id: coach.id,
                   gone: change.gone.map { { id: _1.id, version: _1[:row_version] } }, gone_keys: change.gone.map(&:file_key),
                   added: (added(coach, change, stored, now, by) if change.added), decided: (decided(change, now, by) if change.decided),
                   waiting_since: (now if change.waits_again), opened: change.opened&.id, notices: OwnerNoticeMapper.call(notices, now: now))
        end

        private

        def added(coach, change, stored, now, by)
          { id: SecureRandom.uuid, sport_document_id: change.document.id, provider_id: coach.provider_id, gym_user_id: coach.id, file_key: stored.key,
            file_mime: stored.mime, original_filename: stored.filename, byte_size: stored.byte_size, status: change.added, rejection_reason: nil,
            decided_at: (now if by), decided_by: by&.id, created_at: now, updated_at: now }
        end

        def decided(change, now, by)
          { id: change.decided.id, version: change.decided[:row_version], status: change.status, reason: change.reason, decided_at: now, decided_by: by.id }
        end
      end
    end
  end
end
