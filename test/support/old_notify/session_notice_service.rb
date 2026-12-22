# TEMPORARY (notification service, Task 10; remove in Task 15): today's code, copied before the switch to Notify,
# so the old-vs-new comparisons (test/notify/session_cancelled_compare_test.rb; given and moved, Task 11a:
# test/notify/session_changed_compare_test.rb) can run the old way.
# Unchanged except the namespace: ProviderApp::OldNotify, so ProviderApp's constants are still found.
module ProviderApp
  module OldNotify
    # Who hears that a session changed, and in what words.
    class SessionNoticeService
      # `to`: { type:, id: }. Everyone gets a push, kept in their app's list. `whatsapp` and `email`: those payloads, or nil.
      Notice = Data.define(:to, :type, :title, :body, :data, :whatsapp, :email)

      WHY = {
        "package_ends" => { ar: "باقتك تنتهي قبل هذا الموعد.", en: "Your package ends before then." },
        "busy" => { ar: "لديك حصة أخرى في هذا الموعد.", en: "You already have a session then." }
      }.freeze
      # Nothing was taken yet, or the money is on its way and is settled when it lands.
      PAYING = { ar: "لم يعد مقعدك محجوزًا. إن كنت قد دفعت فستعود الحصة إلى باقتك أو نرد لك المبلغ.",
                 en: "Your seat is no longer held. If you already paid, the session goes back to your package or we refund you." }.freeze

      # `change`: a SessionChangeDto. `by`: the provider's GymUser, or a CoachNa AdminUser.
      def initialize(change, by:) = (@change, @by = change, by)

      # Its clients, then the new coach, the one who had it, and the owner when CoachNa did it. Nobody hears twice, or of what
      # they did themselves.
      def given(note:)
        [ *@change.people.map { client_given(_1, note) },
          *handed_over, owner_given ].compact
      end

      # Its clients, each with one message for the places that moved and one for those that couldn't; then the new coach and the one
      # who had it, or its coach when that stays; and the owner when CoachNa did it. `people`: from SubscriptionService.
      def moved(people, note:)
        @after = After.new(kind: session.kind, starts_at: @change.starts_at, branch: @change.other_branch || session.branch)
        clients = people.group_by { _1.booking.client_id }.sort_by(&:first).flat_map do |_, mine|
          came, left = mine.partition(&:moved?)
          [ (client_moved(came, note) if came.any?), (choose_time(left, note) if left.any?) ]
        end
        [ *clients, *(handed_over if @change.other_coach), *moved_staff ].compact
      end

      # Its clients, each once, also with several places; then its coach, and the owner too when CoachNa did it. `people`: from
      # SubscriptionService.
      def cancelled(people, reason:)
        clients = people.group_by { _1.booking.client_id }.sort_by(&:first).map { |_, mine| client_cancelled(mine, reason) }
        staff = if @by.is_a?(AdminUser) then by_coachna(:cancelled)
        else [ coach_notice(@change.coach, "session_cancelled", { ar: "تم إلغاء الحصة", en: "Session cancelled" }) ]
        end
        [ *clients, *staff ].compact
      end

      # The session at its new time: what SessionCoachPush.line reads.
      After = Data.define(:kind, :starts_at, :branch)
      private_constant :After

      private

      def session = @change.session
      def branch_name = session.branch.name
      def new_name = @change.new_coach.name
      def old_name = @change.coach&.name
      def time(language) = (@times ||= {})[language] ||= SessionTimeText.format(session.starts_at, language)
      def new_time(language) = (@new_times ||= {})[language] ||= SessionTimeText.format(@change.starts_at, language)

      def handed_over
        [ coach_notice(@change.new_coach, "session_assigned", { ar: "تم إسناد حصة إليك", en: "Session assigned to you" }),
          coach_notice(@change.coach, "session_unassigned", { ar: "تم نقل حصتك لمدرب آخر", en: "Session moved to another coach" },
                       suffix: { ar: " · أصبحت مع #{new_name}", en: " · now with #{new_name}" }) ]
      end

      def client_given(person, note)
        group = session.kind == "group"
        body = { ar: "حصتك #{group ? "الجماعية" : "الخاصة"} يوم #{time(:ar)} في #{branch_name} أصبحت مع #{new_name} بدلًا من #{old_name}.#{" ملاحظة: #{note}" if note}",
                 en: "Your #{group ? "group" : "private"} session on #{time(:en)} at #{branch_name} is now with #{new_name} (was #{old_name}).#{" Note: #{note}" if note}" }
        facts = { kind: group ? "group" : "private", whenAr: time(:ar), whenEn: time(:en), branchName: branch_name, providerName: @change.provider.name,
                  newCoachName: new_name, oldCoachName: old_name.to_s, note: note }.compact
        client = person.client
        to = { type: "client", id: client.id }
        Notice.new(to: to, type: "session_coach_changed", title: { ar: "مدرب جديد لحصتك", en: "New coach for your session" }, body: body,
                   data: { screen: "training_bookings", bookingId: person.booking_id }.compact,
                   whatsapp: whatsapp(to, "session_coach_changed", facts),
                   email: email(client, "session_coach_changed", facts))
      end

      # Gyms keep the messages they had. The worker checks the session, its start and its coach when it sends: one changed again
      # since isn't announced.
      def whatsapp(to, template, facts)
        return if @change.gym?

        coach = @change.other_coach
        { recipient: to, template: template, slotId: session.id, startsAt: @change.starts_at.iso8601(3),
          coachId: coach ? (coach.id unless coach.is_owner) : session.coach_id, data: facts }
      end

      def client_moved(people, note)
        client, branch, coach, group = people.first.booking.client, @change.other_branch, @change.other_coach, session.kind == "group"
        place = @change.provider.name
        body = { ar: [ "تم تغيير موعد #{group ? "الحصة الجماعية" : "الحصة الخاصة"} في #{branch_name} مع #{place} من #{time(:ar)} إلى #{new_time(:ar)}.",
                       ("المكان الآن: #{branch.name}." if branch), ("المدرب الآن: #{coach.name}." if coach), ("ملاحظة: #{note}" if note) ],
                 en: [ "Your #{group ? "group session" : "private session"} at #{branch_name} with #{place} moved from #{time(:en)} to #{new_time(:en)}.",
                       ("It is now at #{branch.name}." if branch), ("Your coach is now #{coach.name}." if coach), ("Note: #{note}" if note) ] }
        facts = { **both_times, newBranchName: branch&.name, newCoachName: coach&.name, note: note }.compact
        to = { type: "client", id: client.id }
        Notice.new(to: to, type: "session_rescheduled", title: { ar: "تم تغيير موعد الحصة", en: "Session time changed" }, body: sentences(body),
                   # What a tap opens; nothing while it is only a held seat, which the client doesn't see as a session.
                   data: { screen: "training_bookings", bookingId: people.find { !_1.paying? }&.booking&.id }.compact,
                   whatsapp: whatsapp(to, "session_rescheduled", facts), email: email(client, "session_rescheduled", facts))
      end

      # "Choose another time", to a client who can't come to the new one: why, and what they got back.
      def choose_time(people, note)
        person, client, only_paying = people.find(&:outcome) || people.first, people.first.booking.client, people.all?(&:paying?)
        why, outcome, group, place = WHY.fetch(person.why), person.outcome, session.kind == "group", @change.provider.name
        back = outcome ? SessionCancellation.outcome_sentences(outcome) : (PAYING if only_paying)
        body = { ar: [ "حصتك #{group ? "الجماعية" : "الخاصة"} يوم #{time(:ar)} في #{branch_name} مع #{place} انتقلت إلى #{new_time(:ar)}.",
                       why[:ar], back&.fetch(:ar), ("السبب: #{note}" if note) ],
                 en: [ "Your #{group ? "group" : "private"} session on #{time(:en)} at #{branch_name} with #{place} moved to #{new_time(:en)}.",
                       why[:en], back&.fetch(:en), ("Reason: #{note}" if note) ] }
        # A single session's money goes back, so they have nothing they must choose.
        refund = outcome && outcome[:type] == "refund"
        given = SessionCancellation.email_outcome(outcome) if outcome
        facts = { **both_times, why: person.why, oldStartsAt: session.starts_at.iso8601, outcome: given, paying: (true if only_paying) }.compact
        to = { type: "client", id: client.id }
        Notice.new(to: to, type: "session_choose_time", title: refund ? { ar: "انتقل موعد حصتك", en: "Your session was moved" } : { ar: "اختر موعدًا آخر", en: "Choose another time" },
                   body: sentences(body), data: { screen: "training_bookings", bookingId: (person.booking.id unless person.paying?) }.compact,
                   whatsapp: whatsapp(to, "session_choose_time", facts),
                   # For them it is a cancelled session, if they had booked.
                   email: (email(client, "session_cancelled", cancelled_facts(note, given)) unless only_paying))
      end

      # With several places on one package, the last one's outcome says how many are left in the end.
      # A single session's client may take another session with the same payment instead of the refund (coaches_api
      # switch-options.ts), while the place still runs.
      CHOOSE_INSTEAD = { ar: "يمكنك أيضًا اختيار حصة أخرى من التطبيق بدلًا من استرداد المبلغ.",
                         en: "You can also choose another session in the app instead of the refund." }.freeze
      private_constant :CHOOSE_INSTEAD

      def client_cancelled(people, reason)
        client, outcome, place = people.first.booking.client, people.filter_map(&:outcome).last, @change.provider.name
        back = SessionCancellation.outcome_sentences(outcome) if outcome
        choose = outcome&.fetch(:type) == "refund" && !@change.gym? && @change.provider.status == "approved"
        body = { ar: [ "تم إلغاء #{session.kind == "group" ? "الحصة الجماعية" : "الحصة الخاصة"} يوم #{time(:ar)} في #{branch_name} مع #{place}.", ("السبب: #{reason}" if reason), back&.fetch(:ar),
                       (CHOOSE_INSTEAD[:ar] if choose) ],
                 en: [ "Your #{session.kind == "group" ? "group session" : "private session"} on #{time(:en)} at #{branch_name} with #{place} was cancelled.", ("Reason: #{reason}" if reason), back&.fetch(:en),
                       (CHOOSE_INSTEAD[:en] if choose) ] }
        facts = cancelled_facts(reason, (SessionCancellation.email_outcome(outcome) if outcome))
        to = { type: "client", id: client.id }
        data = { screen: "training_bookings", bookingId: (people.find { _1.outcome&.fetch(:type) == "refund" }&.booking&.id if choose) }.compact
        Notice.new(to: to, type: "session_cancelled", title: { ar: "تم إلغاء الحصة", en: "Session cancelled" }, body: sentences(body), data: data,
                   whatsapp: whatsapp(to, "session_cancelled", facts), email: email(client, "session_cancelled", facts))
      end

      def both_times
        { kind: session.kind == "group" ? "group" : "private", branchName: branch_name, providerName: @change.provider.name,
          oldWhenAr: time(:ar), oldWhenEn: time(:en), newWhenAr: new_time(:ar), newWhenEn: new_time(:en) }
      end

      def cancelled_facts(reason, given)
        { kind: session.kind == "group" ? "group" : "private", whenAr: time(:ar), whenEn: time(:en), branchName: branch_name, providerName: @change.provider.name,
          reason: reason, outcome: given }.compact
      end

      def sentences(body) = body.transform_values { _1.compact.join(" ") }

      # Whoever runs it, when that stays; from CoachNa also the owner, unless they just heard they got it or lost it.
      def moved_staff
        unless @by.is_a?(AdminUser)
          return [] if @change.other_coach

          return [ coach_notice(@change.coach, "session_rescheduled", { ar: "تم تغيير موعد الحصة", en: "Session time changed" }) ]
        end

        by_coachna(:rescheduled, told: @change.other_coach ? [ @change.other_coach.id, @change.coach&.id ] : [])
      end

      # The owner and whoever runs it, but not those in `told`.
      def by_coachna(action, told: [])
        text = AdminActionPush::TEXT.fetch(action)
        [ @change.owner, @change.runner ].compact.uniq(&:id).reject { told.include?(_1.id) }
                                         .map { provider_notice(_1, text[:type], text[:title], coach_id: @change.runner&.id) }
      end

      def email(client, template, facts)
        { to: client.email, template: template, data: facts, firstName: client.full_name.to_s.split.first }.compact if client.email.present?
      end

      def coach_notice(coach, type, title, suffix: {})
        return if coach.nil? || (@by.is_a?(GymUser) && coach.id == @by.id)

        provider_notice(coach, type, title, coach_id: coach.id, suffix: suffix)
      end

      def owner_given
        owner = @change.owner
        return unless @by.is_a?(AdminUser) && owner && [ @change.new_coach.id, @change.coach&.id ].exclude?(owner.id)

        text = AdminActionPush::TEXT.fetch(:coach_changed)
        provider_notice(owner, text[:type], text[:title], coach_id: @change.new_coach.id)
      end

      def provider_notice(person, type, title, coach_id:, suffix: {})
        return if person.status == "removed"

        Notice.new(to: { type: "provider", id: person.id }, type: type, title: title, body: %i[ar en].to_h { [ _1, "#{SessionCoachPush.line(@after || session, _1)}#{suffix[_1]}" ] },
                   data: { screen: "provider_sessions", slotId: session.id, coachId: coach_id }.compact, whatsapp: nil, email: nil)
      end
    end
  end
end
