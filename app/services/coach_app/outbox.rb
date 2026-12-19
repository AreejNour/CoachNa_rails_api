module CoachApp
  # Transactional outbox: write the row inside the caller's transaction, publish after the commit.
  # An unpublished row is re-published by the Node worker's sweeper, so a failed publish is safe.
  module Outbox
    def self.enqueue!(kind:, payload:)
      OutboxMessage.create!(kind: kind, payload: payload).id
    end

    # A push plus the in-app notification it announces, written together (same as Node's
    # enqueuePush): Arabic in title/body, English in title_en/body_en. Clients, coaches and
    # the people of private coaches and academies get a row (a gym's don't); the push then carries its id as notificationId. Returns the outbox id.
    def self.push!(payload:, type:)
      data = payload.with_indifferent_access
      recipient = data[:recipient]
      # Its own transaction (nests inside the caller's): the row and the outbox row commit together.
      OutboxMessage.transaction do
        if %w[client coach].include?(recipient[:type]) || ProviderApp::Notifications.kept?(recipient)
          row = Notification.create!(
            recipient_type: recipient[:type], recipient_id: recipient[:id], type: type,
            title: data.dig(:title, :ar), title_en: data.dig(:title, :en),
            body: data.dig(:body, :ar), body_en: data.dig(:body, :en), data: data[:data] || {}
          )
          data[:notificationId] = row.id
        end
        enqueue_and_publish_after_commit!(kind: "push", payload: data.to_h)
      end
    end

    # For callers that publish right after their write: the publish waits for the outermost
    # transaction to commit (or runs now with none open), and never runs on a rollback.
    def self.enqueue_and_publish_after_commit!(kind:, payload:)
      id = enqueue!(kind: kind, payload: payload)
      ActiveRecord.after_all_transactions_commit { publish_after_commit([ id ]) }
      id
    end

    # Many messages at once, one statement for each table, inside the caller's transaction. Rows come complete, with their ids.
    # After the commit each is published, in order, and all that went out are stamped together.
    def self.save_all!(notifications:, messages:)
      Notification.insert_all!(notifications) if notifications.any?
      return if messages.empty?

      OutboxMessage.insert_all!(messages)
      ActiveRecord.after_all_transactions_commit { publish_all(messages) }
    end

    def self.publish_all(messages)
      sent = messages.filter_map do |message|
        QueuePublisher.publish(routing_key: message[:kind], body: { outboxId: message[:id] }.to_json)
        message[:id]
      rescue StandardError => error
        Rails.logger.error("[outbox] publish failed for #{message[:id]}: #{error.class}")
        nil
      end
      stamp_unless_locked(sent) if sent.any?
    rescue StandardError => error
      Rails.logger.error("[outbox] publish failed: #{error.class}")
    end
    private_class_method :publish_all

    def self.publish_after_commit(ids)
      OutboxMessage.where(id: Array(ids)).find_each do |row|
        QueuePublisher.publish(routing_key: row.kind, body: { outboxId: row.id }.to_json)
        stamp_unless_locked(row.id)
      rescue StandardError => error
        Rails.logger.error("[outbox] publish failed for #{row.id}: #{error.class}")
      end
    rescue StandardError => error
      Rails.logger.error("[outbox] publish failed: #{error.class}")
    end

    # Never wait on the Node worker's row lock (held while it sends): stamp only unlocked,
    # unpublished rows. A locked row is the worker's to stamp.
    def self.stamp_unless_locked(ids)
      unlocked = OutboxMessage.where(id: ids, published_at: nil).lock("FOR UPDATE SKIP LOCKED").select(:id)
      OutboxMessage.where(id: unlocked).update_all(published_at: Time.current)
    end
    private_class_method :stamp_unless_locked
  end
end
