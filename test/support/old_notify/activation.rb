# TEMPORARY (notification service, Task 14a; remove in Task 15): ProviderApp::Activation.tell_owner! as it was before the switch to
# Notify (made public here, for the old-vs-new comparison only). Unchanged otherwise.
module ProviderApp
  module OldNotify
    module Activation
      def self.tell_owner!(coach)
        owner = coach.provider.gym_users.find_by(is_owner: true)
        return if owner.nil? || owner.id == coach.id

        CoachApp::Outbox.push!(
          payload: { recipient: { type: "provider", id: owner.id },
                     title: { ar: "انضم #{coach.name} إلى فريقك", en: "#{coach.name} joined your team" },
                     body: { ar: "يمكنه الآن رؤية حصصه ومراسلة عملائه.", en: "They can now see their sessions and message their clients." },
                     data: { screen: "provider_coaches", coachId: coach.id } },
          type: "coach_joined"
        )
      end
    end
  end
end
