# Locks: none (project owner, 2026-12-20). Booked sessions are not touched.
module ProviderApp
  # The place blocks or unblocks its chat with a client. False when they never wrote to each other. Only the place's own block changes.
  class ChatBlockWriter
    def self.save!(provider_id:, client_id:, user_id:, blocked:, now: Time.current)
      chat = Conversation.training.where(provider_id: provider_id, client_id: client_id)
      values = blocked ? { blocked_by_staff_at: now, blocked_by_staff_id: user_id } : { blocked_by_staff_at: nil, blocked_by_staff_id: nil }
      chat.update_all(values).positive?
    end
  end
end
