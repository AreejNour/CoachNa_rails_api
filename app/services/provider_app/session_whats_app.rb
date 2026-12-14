module ProviderApp
  # The WhatsApp message a client gets when their booked session is cancelled, moved or given to another
  # coach, beside the push and the email. This only writes the outbox row, in the change's transaction. The
  # Node worker (src/queue/whatsapp-worker.ts) finds the phone number and the language when it sends, skips
  # a phone that isn't verified, and skips a message that is no longer true: that is what `slotId`, the
  # start and the coach are for. The phone number is never written here.
  module SessionWhatsApp
    # Gyms keep the messages they had. `data` is what the email of the same name says; `slot` is the session after the change.
    def self.notify!(client, template:, slot:, data:)
      return if slot.provider.kind == "gym"

      payload = { recipient: { type: "client", id: client.id }, template: template, slotId: slot.id,
                  startsAt: slot.starts_at.iso8601(3), coachId: slot.coach_id, data: data }
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "whatsapp", payload: payload)
    end
  end
end
