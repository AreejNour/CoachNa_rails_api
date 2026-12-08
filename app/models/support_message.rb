# The `support_messages` table is owned by the Node API (migration 0043). author_type is 'client',
# 'coach' or 'admin' (author_id is then an admins.id). A message has a body and/or up to 3 photos,
# stored under support/<ticketId>/<uuid>.<ext>.
class SupportMessage < ApplicationRecord
  belongs_to :ticket, class_name: "SupportTicket", inverse_of: :messages

  def admin? = author_type == "admin"
end
