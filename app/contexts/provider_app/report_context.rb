# Query shape: one query for what is reported, with its chat and place. Approved by the project owner 2026-12-20
# (docs/superpowers/specs/2026-12-20-report-and-block-design.md).
module ProviderApp
  # A client's message, or a review about the place, that this staff member may see; nil when there is none. `by_client`: not
  # written by the place itself.
  class ReportContext < ApplicationContext
    Loaded = Data.define(:id, :client_id, :by_client, :hidden)

    # An academy's coach sees the chats of the clients booked with them (TrainingChat.staff_ids), the owner every chat.
    MESSAGE_SQL = <<~SQL.freeze
      SELECT m.id, c.client_id, m.sender_type = 'client' AS by_client, m.hidden_at IS NOT NULL AS hidden
      FROM messages m
      JOIN conversations c ON c.id = m.conversation_id
      WHERE m.id = :id AND c.kind = 'training' AND c.provider_id = :provider_id
        AND (:owner OR EXISTS (SELECT 1 FROM bookings b JOIN session_slots s ON s.id = b.slot_id
                               WHERE b.client_id = c.client_id AND b.provider_id = :provider_id AND b.status = 'booked'
                                 AND s.status <> 'cancelled' AND s.coach_id = :user_id))
    SQL

    # The list of reviews is the owner's.
    REVIEW_SQL = <<~SQL.freeze
      SELECT id, client_id, true AS by_client, status = 'hidden' AS hidden FROM training_reviews WHERE id = :id AND provider_id = :provider_id AND :owner
    SQL

    def self.load(provider_id:, user:, type:, id:)
      found = rows(type == "message" ? MESSAGE_SQL : REVIEW_SQL, id: id, provider_id: provider_id, user_id: user.id, owner: user.is_owner).first
      found && Loaded.new(**found.symbolize_keys)
    end
  end
end
