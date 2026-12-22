# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
require_relative "coach_notice_service"
require_relative "owner_notice_mapper"

module Admin
  module OldNotify
    # The team's decision on an academy's coach. Their files are decided one by one (DecideSportFileOrchestrator).
    module CoachApprovalDecision
      class Error < StandardError; end

      class << self
        def approve!(coach:, admin:)
          decide!(coach) do
            raise Error, "This coach is already approved." if coach.approval_status == "approved"
            raise Error, "Approve every document first." unless ProviderApp::CoachDocumentsDto.load([ coach ]).for(coach).approved?

            coach.update!(approval_status: "approved", approval_reason: nil, approval_decided_at: Time.current, approval_decided_by: admin.id)
            tell!(coach) { _1.approved(standing(coach)) }
          end
        end

        # Also takes back an approval: clients can't book them any more, and booked sessions stay.
        def reject!(coach:, admin:, reason:)
          text = reason!(reason)
          decide!(coach) do
            raise Error, "This coach is already rejected." if coach.approval_status == "rejected"

            coach.update!(approval_status: "rejected", approval_reason: text, approval_decided_at: Time.current, approval_decided_by: admin.id)
            tell!(coach) { _1.rejected(text) }
          end
        end

        # What to write to the owner when files were rejected: their reasons, each with its document.
        def suggested_reason(documents)
          documents.entries.select { _1.open&.status == "rejected" }.map { "#{_1.document.name_en}: #{_1.open.rejection_reason}" }.join("\n")
        end

        def reason!(value)
          text = Admin::ReasonText.clean(value)
          raise Error, "Write a reason, so the owner knows what to fix." if text.empty?
          raise Error, "The reason must be #{Admin::ReasonText::MAX} characters or fewer." if Admin::ReasonText.too_long?(text)

          text
        end

        private

        def decide!(coach)
          coach.with_lock do
            raise Error, "This coach was removed." if coach.status == "removed"

            yield
          end
          coach
        end

        def tell!(coach)
          notice = yield ProviderApp::OldNotify::CoachNoticeService.new(coach, owner: ProviderApp::CoachDocumentsContext.owner(coach.provider_id))
          rows = ProviderApp::OldNotify::OwnerNoticeMapper.call([ notice ], now: Time.current)
          CoachApp::Outbox.save_all!(notifications: rows.notifications, messages: rows.messages)
        end

        # What is left before clients can book an approved coach (CoachNoticeService::APPROVED).
        def standing(coach)
          provider = coach.provider
          return :academy_waits if provider.status != "approved"
          return :no_times if provider.availability_rules.where(published: true, coach_id: coach.is_owner ? [ nil, coach.id ] : coach.id).none?

          Admin::ProviderGoLive.missing(provider).empty? ? :open : :gaps
        end
      end
    end
  end
end
