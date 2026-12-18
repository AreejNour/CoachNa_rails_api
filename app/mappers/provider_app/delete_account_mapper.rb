module ProviderApp
  # What the services decided about a deleted account, as rows with the tables' own columns, and the messages that go out.
  class DeleteAccountMapper
    # Rows that change carry `version` (see DeleteAccountContext). `forget_*`: rows deleted whatever they hold now.
    # `card_keys`, `document_paths`: files deleted after the save. `notifications`, `pushes`: the bell rows and their pushes.
    Rows = Data.define(:now, :people, :place, :place_change, :stop_times, :cancel_sessions, :delete_sessions, :end_packages, :flag_payments,
                       :retag_catalog, :forget_people, :forget_phones, :forget_cards, :forget_documents, :card_keys, :document_paths,
                       :notifications, :pushes)

    def self.call(...) = new(...).call

    def initialize(account, erase:, stopped:, clear:, packages:)
      @account, @erase, @stopped, @clear, @packages = account, erase, stopped, clear, packages
      @now = account.now
    end

    def call
      messages = [ owner_message, *client_messages ].compact
      Rows.new(
        now: @now,
        people: @erase.people.map { { id: _1.id, version: _1.version, phone: AccountService.placeholder_phone(_1.id) } },
        place: @erase.place && { id: @erase.place.id, version: @erase.place.version },
        place_change: @erase.place && { provider_id: @erase.place.id, from_status: @account.provider.status, to_status: "deleted",
                                         reason: "Deleted by its owner from the coach app", created_at: @now },
        stop_times: @stopped.map { read(_1) },
        cancel_sessions: @clear.cancel.map(&:id), delete_sessions: @clear.delete.map(&:id),
        end_packages: @packages.packages.map { read(_1) },
        flag_payments: @packages.payments.map { { id: _1.payment_id, version: _1.payment_version } },
        retag_catalog: @packages.catalog.map { { id: _1.id, version: _1.version, sport: _1.sport } },
        forget_people: @erase.people.map(&:id), forget_phones: @erase.people.map(&:phone).compact.uniq,
        forget_cards: @erase.card_keys.keys, forget_documents: @erase.document_paths.keys,
        card_keys: @erase.card_keys.values.compact, document_paths: @erase.document_paths.values.compact,
        notifications: messages.map { notification(_1) }, pushes: messages.map { push(_1) }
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
                  body: { ar: "حذف حسابه في كوتشنا. توقفت مواعيده الأسبوعية وحُذفت حصصه الفارغة القادمة.",
                          en: "They deleted their CoachNa account. Their weekly times stopped and their empty coming sessions were removed." },
                  data: { screen: "provider_coaches" })
    end

    # The place closed: each client with a package they still use hears it once. An academy is named; a private coach is
    # a person who deleted their account, so never.
    def client_messages
      text = @account.academy? ? academy_closed(@account.provider.name) : coach_closed
      @packages.packages.map(&:client_id).uniq.map do |client_id|
        Message.new(id: SecureRandom.uuid, type: "provider_closed", recipient: { type: "client", id: client_id }, **text, data: { screen: "training_bookings" })
      end
    end

    def academy_closed(name)
      { title: { ar: "انتهت باقتك مع #{name}", en: "Your package with #{name} has ended" },
        body: { ar: "أغلقت #{name} حسابها في كوتشنا. سيتواصل معك فريق كوتشنا بخصوص استرداد ما دفعته.",
                en: "#{name} closed their CoachNa account. The CoachNa team will contact you about a refund." } }
    end

    def coach_closed
      { title: { ar: "انتهت باقتك مع مدربك الخاص", en: "Your package with your private coach has ended" },
        body: { ar: "أغلق مدربك الخاص حسابه في كوتشنا. سيتواصل معك فريق كوتشنا بخصوص استرداد ما دفعته.",
                en: "Your private coach closed their CoachNa account. The CoachNa team will contact you about a refund." } }
    end

    # As CoachApp::Outbox.push! writes them: Arabic in title/body, English in title_en/body_en.
    def notification(message)
      { id: message.id, recipient_type: message.recipient[:type], recipient_id: message.recipient[:id], type: message.type,
        title: message.title[:ar], body: message.body[:ar], title_en: message.title[:en], body_en: message.body[:en], data: message.data, created_at: @now }
    end

    def push(message)
      payload = { recipient: message.recipient, title: message.title, body: message.body, data: message.data, notificationId: message.id }
      { id: SecureRandom.uuid, kind: "push", payload: payload, created_at: @now }
    end
  end
end
