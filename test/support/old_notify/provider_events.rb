# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
module ProviderApp
  module OldNotify
    # Queue messages (push and email) to a provider's owner for the team's decisions. Call inside the
    # transaction that makes the change: the rows commit with it and publish after the commit. The push
    # goes to the owner's gym user (device tokens of type "provider"); the email, to the owner's email.
    # Wording mirrors CoachApp::CoachEvents, with provider screens.
    module ProviderEvents
      PUSH = CoachApp::CoachEvents::PUSH.transform_values { |spec| spec.dup }.tap do |push|
        push[:approved][:screen] = "provider_home"
        push[:needs_changes][:screen] = "provider_needs_changes"
        push[:rejected][:screen] = "provider_account_inactive"
        push[:suspended][:screen] = "provider_account_inactive"
        push[:reactivated][:screen] = "provider_home"
        push[:deactivated][:screen] = "provider_account_inactive"
      end.freeze

      EMAIL = {
        approved: "provider_approved",
        needs_changes: "provider_needs_changes",
        rejected: "provider_rejected",
        suspended: "provider_suspended",
        reactivated: "provider_reactivated",
        deactivated: "provider_deactivated"
      }.freeze

      # Approved, and still hidden: clients see a private coach or academy from the first weekly time.
      HIDDEN = {
        times: { "ar" => "لا يراك العملاء بعد. أضف مواعيدك الأسبوعية.", "en" => "Clients can't see you yet. Add your weekly times." },
        several: { "ar" => "لا يراك العملاء بعد. افتح التطبيق لمعرفة ما ينقص.", "en" => "Clients can't see you yet. Open the app to see what is missing." }
      }.freeze

      def self.notify_owner!(provider, event, reason: nil)
        owner = provider.gym_users.find_by(is_owner: true)
        return if owner.nil?

        gaps = event == :approved && provider.kind != "gym" ? Admin::ProviderGoLive.missing(provider) : []
        push_owner!(owner, event, body: gaps.any? ? HIDDEN[gaps == [ "schedule" ] ? :times : :several] : nil)
        email_owner!(owner, event, reason: reason, hidden: gaps.any?)
      end

      # The notification type "coach_status" is reused: it is the Node/Rails NotificationType for account
      # status pushes.
      def self.push_owner!(owner, event, body: nil)
        spec = PUSH.fetch(event)
        CoachApp::Outbox.push!(
          payload: { recipient: { type: "provider", id: owner.id }, title: spec[:title], body: body || spec[:body],
                     data: { screen: spec[:screen] } },
          type: "coach_status"
        )
      end

      # The team rejected one of their documents. The words are the nutrition coach's.
      def self.document_needs_replacement_push!(provider)
        owner = provider.gym_users.find_by(is_owner: true)
        return if owner.nil?

        CoachApp::Outbox.push!(
          payload: { recipient: { type: "provider", id: owner.id }, **CoachApp::CoachEvents::DOCUMENT_NEEDS_REPLACEMENT,
                     data: { screen: "provider_documents" } },
          type: "document_rejected"
        )
      end

      # Skipped, with a log line naming only the gym user id, when the owner has no email.
      def self.email_owner!(owner, event, reason: nil, hidden: false)
        if owner.email.blank?
          Rails.logger.info("[provider_events] no email for gym user #{owner.id}; skipped #{EMAIL.fetch(event)}")
          return nil
        end

        data = { firstName: owner.name.to_s.split.first }
        data[:reason] = reason if reason
        data[:hidden] = true if hidden
        CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email",
                                                          payload: { to: owner.email, template: EMAIL.fetch(event), data: data })
      end
    end
  end
end
