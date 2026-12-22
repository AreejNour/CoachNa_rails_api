module ProviderApp
  # The WhatsApp message telling the owner of an account the team created (still "invited", no password) to activate it in the
  # coach app (notify invite.owner; the Node worker sends it, Task 19). Queued after the account is committed; the admin can
  # resend from the provider page. Returns true when it was queued (it then goes out with retries; a failure shows in the
  # outbox row and the worker's log), false when the owner has nothing to activate.
  module OwnerInvite
    def self.deliver(provider)
      owner = provider.owner
      return false unless owner && owner.status == "invited"

      Notify.call!(type: "invite.owner", channels: %w[whatsapp], to: { type: "provider", id: owner.id }, refs: { gymUserId: owner.id })
      true
    end
  end
end
