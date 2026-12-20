module ProviderApp
  # "Choose another time": to a client whose session moved to a time they can't come to (MoveClients). Says why,
  # what they got back, and asks them to choose. A push + in-app notification and a WhatsApp message; a client who had
  # booked also gets the "session cancelled" email, which is what it is for them. Written inside the move's transaction.
  module ChooseTimeNotice
    WHY = {
      "package_ends" => { ar: "باقتك تنتهي قبل هذا الموعد.", en: "Your package ends before then." },
      "busy" => { ar: "لديك حصة أخرى في هذا الموعد.", en: "You already have a session then." }
    }.freeze
    # Nothing was taken yet, or the money is on its way and is settled when it lands.
    PAYING = { ar: "لم يعد مقعدك محجوزًا. إن كنت قد دفعت فستعود الحصة إلى باقتك أو نرد لك المبلغ.",
               en: "Your seat is no longer held. If you already paid, the session goes back to your package or we refund you." }.freeze

    # `left`: the client's MoveClients::Person entries that didn't move. `was`: the session before the move.
    def self.call(client, left, slot, provider, was, note)
      person = left.find(&:outcome) || left.first
      old_start = Time.iso8601(was[:startsAt])
      old = { ar: ProviderApp::SessionTimeText.format(old_start, :ar), en: ProviderApp::SessionTimeText.format(old_start, :en) }
      new = { ar: ProviderApp::SessionTimeText.format(slot.starts_at, :ar), en: ProviderApp::SessionTimeText.format(slot.starts_at, :en) }
      why = WHY.fetch(person.why)
      back = person.outcome ? ProviderApp::SessionCancellation.outcome_sentences(person.outcome) : (PAYING if left.all?(&:paying?))
      kind = slot.kind == "group" ? { ar: "الجماعية", en: "group" } : { ar: "الخاصة", en: "private" }

      body = { ar: "حصتك #{kind[:ar]} يوم #{old[:ar]} في #{was[:branchName]} مع #{provider.name} انتقلت إلى #{new[:ar]}. #{why[:ar]}",
               en: "Your #{kind[:en]} session on #{old[:en]} at #{was[:branchName]} with #{provider.name} moved to #{new[:en]}. #{why[:en]}" }
      body = { ar: "#{body[:ar]} #{back[:ar]}", en: "#{body[:en]} #{back[:en]}" } if back
      body = { ar: "#{body[:ar]} السبب: #{note}", en: "#{body[:en]} Reason: #{note}" } if note
      # A single session's money goes back, so they have nothing they must choose.
      refund = person.outcome && person.outcome[:type] == "refund"
      title = refund ? { ar: "انتقل موعد حصتك", en: "Your session was moved" } : { ar: "اختر موعدًا آخر", en: "Choose another time" }
      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: client.id }, title: title, body: body,
                   data: { screen: "training_bookings", bookingId: (person.booking.id unless person.paying?) }.compact },
        type: "session_choose_time"
      )

      data = { kind: slot.kind == "group" ? "group" : "private", branchName: was[:branchName], providerName: provider.name,
               oldWhenAr: old[:ar], oldWhenEn: old[:en], newWhenAr: new[:ar], newWhenEn: new[:en], why: person.why,
               oldStartsAt: was[:startsAt] }
      data[:outcome] = ProviderApp::SessionCancellation.email_outcome(person.outcome) if person.outcome
      data[:paying] = true if back.equal?(PAYING)
      ProviderApp::SessionWhatsApp.notify!(client, template: "session_choose_time", slot: slot, data: data)
      email!(client, slot, provider, was, old, person, note) unless left.all?(&:paying?)
    end

    def self.email!(client, slot, provider, was, old, person, note)
      return if client.email.blank?

      data = { kind: slot.kind == "group" ? "group" : "private", whenAr: old[:ar], whenEn: old[:en], branchName: was[:branchName], providerName: provider.name }
      data[:reason] = note if note
      data[:outcome] = ProviderApp::SessionCancellation.email_outcome(person.outcome) if person.outcome
      payload = { to: client.email, template: "session_cancelled", data: data }
      first = client.full_name.to_s.split.first
      payload[:firstName] = first if first
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: payload)
    end
    private_class_method :email!
  end
end
