module Admin
  # Decides whether the admin panel may edit a provider's branches and packages. Only private
  # coaches (trainer) and academies may be edited, and not once they are rejected or deactivated.
  module ProviderEditing
    class Error < StandardError; end

    KINDS = %w[trainer academy].freeze
    BLOCKED_STATUSES = %w[rejected deactivated deleted].freeze

    def self.editable?(provider)
      KINDS.include?(provider.kind) && !BLOCKED_STATUSES.include?(provider.status)
    end

    # +sessions+: the Sessions pages also work for a deactivated provider (sessions can still be cancelled).
    def self.check!(provider, sessions: false)
      unless KINDS.include?(provider.kind)
        raise Error, "Only private coaches and academies can be edited here."
      end

      blocked = sessions ? %w[rejected deleted].include?(provider.status) : BLOCKED_STATUSES.include?(provider.status)
      if blocked
        label = provider.kind == "trainer" ? "private coach" : "academy"
        raise Error, "This #{label} is #{provider.status} and can't be edited."
      end

      nil
    end
  end
end
