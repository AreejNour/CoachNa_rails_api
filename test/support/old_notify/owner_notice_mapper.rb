# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
module ProviderApp
  module OldNotify
    # Notices for academy owners as rows: the one in the app's list, its push, and an email when the notice asks for one and there is an
    # address.
    class OwnerNoticeMapper
      Rows = Data.define(:notifications, :messages)

      class << self
        # `notices`: from CoachNoticeService. One without an owner is left out.
        def call(notices, now:)
          kept = notices.select(&:owner).map { [ SecureRandom.uuid, _1 ] }
          messages = kept.flat_map { |id, notice| [ [ "push", push(id, notice) ], ([ "email", email(notice) ] if notice.email && notice.owner.email.present?) ].compact }
          # Each a moment after the one before, so they keep their order.
          Rows.new(notifications: kept.map { |id, notice| notification(id, notice, now) },
                   messages: messages.map.with_index { |(kind, payload), i| { id: SecureRandom.uuid, kind: kind, payload: payload, created_at: now + Rational(i, 1_000_000) } })
        end

        private

        def notification(id, notice, now)
          { id: id, recipient_type: "provider", recipient_id: notice.owner.id, type: notice.type, title: notice.title[:ar], title_en: notice.title[:en],
            body: notice.body[:ar], body_en: notice.body[:en], data: notice.data, created_at: now }
        end

        def push(id, notice)
          { recipient: { type: "provider", id: notice.owner.id }, title: notice.title, body: notice.body, data: notice.data, notificationId: id }
        end

        def email(notice)
          { to: notice.owner.email, template: "academy_coach_update",
            data: { firstName: notice.owner.name.to_s.split.first, titleAr: notice.title[:ar], titleEn: notice.title[:en], bodyAr: notice.body[:ar], bodyEn: notice.body[:en], fix: notice.fix } }
        end
      end
    end
  end
end
