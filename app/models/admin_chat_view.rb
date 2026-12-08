# One row each time an admin opens a conversation in the admin panel (the `admin_chat_views`
# table, created by the Node migration). The only thing the read-only chat pages write.
class AdminChatView < ApplicationRecord
  belongs_to :admin_user, foreign_key: :admin_id, inverse_of: false
  belongs_to :conversation
end
