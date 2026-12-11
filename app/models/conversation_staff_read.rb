# One provider staff member's read cursor in a training conversation (the `conversation_staff_reads`
# table, created by the Node migration). Unread for that person = client messages after last_read_at.
class ConversationStaffRead < ApplicationRecord
  self.primary_key = %i[conversation_id gym_user_id]

  belongs_to :conversation
  belongs_to :gym_user
end
