# The `conversations` table is shared with the Node API. A conversation is either 'nutrition' (one
# per subscription; the coach side is Rails, `coach_last_read_at` is the coach's read cursor) or
# 'training' (one per client + provider; each staff member's read cursor is a conversation_staff_reads
# row). Every nutrition path must go through `Conversation.nutrition`.
class Conversation < ApplicationRecord
  KINDS = %w[nutrition training].freeze

  belongs_to :subscription, optional: true
  belongs_to :client, optional: true
  belongs_to :provider, optional: true
  has_many :messages, dependent: :destroy
  has_many :staff_reads, class_name: "ConversationStaffRead", dependent: :delete_all

  scope :nutrition, -> { where(kind: "nutrition") }
  scope :training, -> { where(kind: "training") }

  # The subscription's nutrition chat, made once (the Node API does the same when the client opens it).
  def self.open_nutrition!(subscription)
    insert({ kind: "nutrition", subscription_id: subscription.id }, unique_by: :conversations_subscription_id_unique)
  end
end
