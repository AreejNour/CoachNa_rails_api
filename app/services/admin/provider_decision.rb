module Admin
  # Six state-machine actions for gym/provider status, executed atomically (guard + provider update
  # + audit row + owner push/email in one transaction). Mirrors Admin::CoachDecision.
  module ProviderDecision
    class Error < StandardError; end

    # pending_review → approved
    def self.approve!(provider:, admin:, commission:)
      percent = parse_commission(commission)
      transition!(
        provider, admin, event: :approved,
        from: %w[pending_review], to: "approved", reason: nil, commission: percent, approve_documents: true,
        attrs: { status: "approved", commission_percent: percent, reviewed_at: Time.current, rejection_reason: nil }
      )
    end

    # pending_review → incomplete
    def self.request_changes!(provider:, admin:, reason:)
      stripped = require_reason!(reason)
      transition!(provider, admin, event: :needs_changes, from: %w[pending_review], to: "incomplete", reason: stripped,
        attrs: { status: "incomplete", rejection_reason: stripped, reviewed_at: Time.current })
    end

    # pending_review → rejected
    def self.reject!(provider:, admin:, reason:)
      stripped = require_reason!(reason)
      transition!(provider, admin, event: :rejected, from: %w[pending_review], to: "rejected", reason: stripped,
        attrs: { status: "rejected", rejection_reason: stripped, reviewed_at: Time.current })
    end

    # approved → suspended
    def self.suspend!(provider:, admin:, reason:)
      stripped = require_reason!(reason)
      transition!(provider, admin, event: :suspended, from: %w[approved], to: "suspended", reason: stripped,
        attrs: { status: "suspended" })
    end

    # suspended → approved
    def self.reactivate!(provider:, admin:, reason:)
      stripped = require_reason!(reason)
      transition!(provider, admin, event: :reactivated, from: %w[suspended], to: "approved", reason: stripped,
        attrs: { status: "approved" })
    end

    # approved OR suspended → deactivated
    def self.deactivate!(provider:, admin:, reason:)
      stripped = require_reason!(reason)
      transition!(provider, admin, event: :deactivated, from: %w[approved suspended], to: "deactivated", reason: stripped,
        attrs: { status: "deactivated" })
    end

    # -------------------------------------------------------------------------
    private_class_method def self.transition!(provider, admin, event:, from:, to:, reason:, attrs:, commission: nil,
                                                  approve_documents: false)
      current_status = provider.status
      unless from.include?(current_status)
        raise Error, "Cannot perform this action: provider is #{current_status} (expected one of: #{from.join(", ")})"
      end

      Provider.transaction do
        provider.update!(attrs)
        # Approving the provider approves everything they sent, including any the team had rejected.
        provider.documents.update_all(status: "approved", rejection_reason: nil, updated_at: Time.current) if approve_documents
        provider.provider_status_changes.create!(
          admin_id: admin.id, from_status: current_status, to_status: to,
          reason: reason, commission_percent: commission
        )
        ProviderApp::ProviderEvents.notify_owner!(provider, event, reason: reason)
      end

      provider.reload
    end

    private_class_method def self.parse_commission(value)
      percent = Float(value.to_s, exception: false)
      raise Error, "COMMISSION must be a number from 0 to 100." unless percent&.between?(0, 100)

      percent
    end

    private_class_method def self.require_reason!(reason)
      stripped = reason.to_s.strip
      raise Error, "Reason can't be blank." if stripped.empty?

      stripped
    end
  end
end
