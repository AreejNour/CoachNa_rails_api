# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
require_relative "provider_events"

module Admin
  module OldNotify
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
          ProviderApp::OldNotify::ProviderEvents.notify_owner!(provider, event, reason: reason)
        end

        provider.reload
      end

      private_class_method def self.parse_commission(value)
        Admin::Numbers.percent(value)
      rescue ArgumentError
        raise Error, "Commission must be a number from 0 to 100, with at most 2 decimals."
      end

      private_class_method def self.require_reason!(reason)
        stripped = Admin::ReasonText.clean(reason)
        raise Error, "Reason can't be blank." if stripped.empty?
        raise Error, "Reason must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(stripped)

        stripped
      end
    end
  end
end
