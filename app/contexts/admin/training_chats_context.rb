# Query shape, owner decisions 2026-12-24 (milestone 7c, https://claude.ai/artifact/983T6A4eAdfq5LcJWLkntM):
# the list: the next 51 academy and private-coach chats with a message, latest first (conversations_training_last_idx),
# names by id (preload); the last message of each chat on the page (one LATERAL lookup per chat,
# messages_conversation_sent_idx) and their message counts (same index). No total, no search. Locks: none (reads only).
module Admin
  # Chats between clients and academies or private coaches.
  class TrainingChatsContext < ApplicationContext
    PER_PAGE = 50

    Page = Data.define(:rows, :last_messages, :counts, :page, :next_page)

    LAST_SQL = <<~SQL.freeze
      SELECT c.id AS conversation_id, m.body, m.sent_at, m.sender_type, m.attachment_key IS NOT NULL AS photo
      FROM unnest(CAST(:ids AS uuid[])) AS c(id)
      JOIN LATERAL (SELECT body, sent_at, sender_type, attachment_key FROM messages
                    WHERE conversation_id = c.id ORDER BY sent_at DESC, id DESC LIMIT 1) m ON true
    SQL

    COUNT_SQL = <<~SQL.freeze
      SELECT conversation_id, count(*) AS n FROM messages WHERE conversation_id = ANY(CAST(:ids AS uuid[])) GROUP BY conversation_id
    SQL

    def self.load(page:)
      list = Conversation.training.where.not(last_message_at: nil).includes(:client, :provider)
                         .order(Arel.sql("last_message_at DESC NULLS LAST, id"))
                         .offset((page - 1) * PER_PAGE).limit(PER_PAGE + 1).to_a
      shown = list.first(PER_PAGE)
      ids = uuid_list(shown.map(&:id))
      last = shown.empty? ? {} : rows(LAST_SQL, ids: ids).index_by { _1["conversation_id"] }
      counts = shown.empty? ? {} : rows(COUNT_SQL, ids: ids).to_h { [ _1["conversation_id"], _1["n"].to_i ] }
      Page.new(rows: shown, last_messages: last, counts: counts, page: page, next_page: list.size > PER_PAGE)
    end
  end
end
