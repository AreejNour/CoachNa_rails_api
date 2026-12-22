# TEMPORARY (notification service, Task 10; remove in Task 15): today's code, copied before the switch to Notify,
# so the old-vs-new comparison (test/notify/session_cancelled_compare_test.rb) can run the old way.
# Unchanged except the namespace: ProviderApp::OldNotify, so ProviderApp's constants are still found.
module ProviderApp
  module OldNotify
    # What the services decided about a deleted account, as rows with the tables' own columns, and the messages that go out.
    class DeleteAccountMapper
      # Rows that change carry `version` (see DeleteAccountContext). `forget_*`: rows deleted whatever they hold now.
      # `sport_file_keys`, `document_paths`: files deleted after the save. `notifications`: the bell rows. `outbox`: their pushes, and an
      # email and a WhatsApp message for each booked session that is cancelled.
      Rows = Data.define(:now, :by, :people, :place, :leaving, :place_change, :stop_times, :cancel_sessions, :delete_sessions, :end_packages, :flag_payments,
                         :retag_catalog, :forget_people, :forget_phones, :forget_sport_files, :forget_documents, :sport_file_keys, :document_paths,
                         :notifications, :outbox)

      def self.call(...) = new(...).call

      def initialize(account, erase:, stopped:, clear:, packages:)
        @account, @erase, @stopped, @clear, @packages = account, erase, stopped, clear, packages
        @now = account.now
      end

      def call
        messages = [ owner_message, *client_messages ].compact
        Rows.new(
          now: @now, by: @account.user.id,
          people: @erase.people.map { { id: _1.id, version: _1.version, phone: AccountService.placeholder_phone(_1.id), mark: _1.mark } },
          place: @erase.place && { id: @erase.place.id, version: @erase.place.version },
          leaving: { provider_id: @account.provider.id, coach_id: (@account.user.id unless @account.owner?) },
          place_change: @erase.place && { provider_id: @erase.place.id, from_status: @account.provider.status, to_status: "deleted",
                                           reason: "Deleted by its owner from the coach app", created_at: @now },
          stop_times: @stopped.map { read(_1) },
          cancel_sessions: @clear.cancel.map { read(_1) }, delete_sessions: @clear.delete.map { read(_1) },
          end_packages: @packages.packages.map { read(_1) },
          flag_payments: @packages.payments.map { { id: _1.payment_id, version: _1.payment_version } },
          retag_catalog: @packages.catalog.map { { id: _1.id, version: _1.version, sport_id: _1.sport_id } },
          forget_people: @erase.people.map(&:id), forget_phones: @erase.people.map(&:phone).compact.uniq,
          forget_sport_files: @erase.sport_file_keys.keys, forget_documents: @erase.document_paths.keys,
          sport_file_keys: @erase.sport_file_keys.values.compact, document_paths: @erase.document_paths.values.compact,
          notifications: messages.map { notification(_1) }, outbox: messages.map { push(_1) } + cancelled_session_messages
        )
      end

      private

      Message = Data.define(:id, :type, :recipient, :title, :body, :data)

      def read(row) = { id: row.id, version: row.version }

      # An academy coach left: the owner hears it.
      def owner_message
        return unless @erase.tell_owner

        name = @erase.leaving_name
        Message.new(id: SecureRandom.uuid, type: "coach_left", recipient: { type: "provider", id: @erase.tell_owner },
                    title: { ar: "غادر #{name} الأكاديمية", en: "#{name} left the academy" },
                    body: { ar: "حذف حسابه في تمارينو. توقفت مواعيده الأسبوعية وحُذفت حصصه الفارغة القادمة.",
                            en: "They deleted their Tamareeno account. Their weekly times stopped and their empty coming sessions were removed." },
                    data: { screen: "provider_coaches" })
      end

      # The place closed: each client with a package they still use or a session ahead hears it once. An academy is named; a private coach is
      # a person who deleted their account, so never.
      def client_messages
        text = @account.academy? ? academy_closed(@account.provider.name) : coach_closed
        booked = @account.seats.to_set(&:client_id)
        (@packages.packages.map(&:client_id) | booked.to_a).map do |client_id|
          Message.new(id: SecureRandom.uuid, type: "provider_closed", recipient: { type: "client", id: client_id }, **(booked.include?(client_id) ? sessions_cancelled(text) : text), data: { screen: "training_bookings" })
        end
      end

      def sessions_cancelled(text)
        { title: { ar: "أُلغيت حصصك القادمة", en: "Your coming sessions were cancelled" }, body: text[:body] }
      end

      # Nobody should turn up to a cancelled session: an email and a WhatsApp message for each, as when the owner cancels one
      # (SessionNoticeService#cancelled). `closed` and `unnamed` let the Node worker say why, and not name a private coach.
      def cancelled_session_messages
        @account.seats.uniq { [ _1.client_id, _1.session.id ] }.flat_map do |seat|
          session = seat.session
          data = { kind: session.kind == "group" ? "group" : "private", whenAr: SessionTimeText.format(session.starts_at, :ar),
                   whenEn: SessionTimeText.format(session.starts_at, :en), branchName: seat.branch_name, providerName: @account.provider.name, closed: true }
          data.merge!(branchName: "the usual place", providerName: "your private coach", unnamed: true) unless @account.academy?
          whatsapp = { recipient: { type: "client", id: seat.client_id }, template: "session_cancelled", slotId: session.id,
                       startsAt: session.starts_at.iso8601(3), coachId: session.coach_id, data: data }
          email = { to: seat.email, template: "session_cancelled", data: data, firstName: seat.client_name.to_s.split.first }.compact if seat.email.present?
          [ outbox("whatsapp", whatsapp), (outbox("email", email) if email) ].compact
        end
      end

      def academy_closed(name)
        { title: { ar: "انتهت باقتك مع #{name}", en: "Your package with #{name} has ended" },
          body: { ar: "أغلقت #{name} حسابها في تمارينو. سيتواصل معك فريق تمارينو بخصوص استرداد ما دفعته.",
                  en: "#{name} closed their Tamareeno account. The Tamareeno team will contact you about a refund." } }
      end

      def coach_closed
        { title: { ar: "انتهت باقتك مع مدربك الخاص", en: "Your package with your private coach has ended" },
          body: { ar: "أغلق مدربك الخاص حسابه في تمارينو. سيتواصل معك فريق تمارينو بخصوص استرداد ما دفعته.",
                  en: "Your private coach closed their Tamareeno account. The Tamareeno team will contact you about a refund." } }
      end

      # As CoachApp::Outbox.push! writes them: Arabic in title/body, English in title_en/body_en.
      def notification(message)
        { id: message.id, recipient_type: message.recipient[:type], recipient_id: message.recipient[:id], type: message.type,
          title: message.title[:ar], body: message.body[:ar], title_en: message.title[:en], body_en: message.body[:en], data: message.data, created_at: @now }
      end

      def push(message)
        payload = { recipient: message.recipient, title: message.title, body: message.body, data: message.data, notificationId: message.id }
        outbox("push", payload)
      end

      def outbox(kind, payload) = { id: SecureRandom.uuid, kind: kind, payload: payload, created_at: @now }
    end
  end
end
