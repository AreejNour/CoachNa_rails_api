module ProviderApp
  # One training-chat message as the staff app sees it (same fields as the Node client API, from the
  # staff side): `fromMe` = sent by this staff member; `sender` = { name, role } with role 'owner' |
  # 'coach' | nil (private coach) for staff and 'client' for the client; `read` = the client read a
  # staff message (read_at), or, for a client message, this staff member has read it.
  class TrainingChatJson
    def initialize(provider, client_id, user, last_read_at)
      @provider = provider
      @client_id = client_id
      @user = user
      @last_read_at = last_read_at
      @staff = {}
      @client = nil
    end

    def call(message)
      staff = message.sender_type == "staff"
      {
        id: message.id,
        senderType: staff ? "staff" : "client",
        body: (message.body unless message.hidden_at),
        photoUrl: message.photo? && message.hidden_at.nil? ? "/provider/chats/#{@client_id}/messages/#{message.id}/photo" : nil,
        sentAt: message.sent_at.iso8601,
        fromMe: staff && message.sender_id == @user.id,
        sender: staff ? staff_sender(message.sender_id) : { name: client_first_name, role: "client" },
        read: staff ? !message.read_at.nil? : (!@last_read_at.nil? && @last_read_at >= message.sent_at),
        clientRef: message.client_ref,
        # Hidden by the team after a report: no text and no photo.
        hidden: !message.hidden_at.nil?
      }
    end

    private

    def staff_sender(id)
      @staff[id] ||= begin
        gu = GymUser.find_by(id: id)
        role = @provider.kind == "academy" ? (gu&.is_owner ? "owner" : "coach") : nil
        { name: gu&.name.to_s.strip.split.first.to_s, role: role }
      end
    end

    def client_first_name
      @client ||= Client.find_by(id: @client_id)&.full_name.to_s.strip.split.first.to_s
    end
  end
end
