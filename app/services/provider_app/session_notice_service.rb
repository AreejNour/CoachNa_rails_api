module ProviderApp
  # Who hears that a session changed, and in what words.
  class SessionNoticeService
    # `to`: { type:, id: }. Everyone gets a push, kept in their app's list. `whatsapp` and `email`: those payloads, or nil.
    Notice = Data.define(:to, :type, :title, :body, :data, :whatsapp, :email)

    # `change`: a SessionChangeDto. `by`: the provider's GymUser, or a CoachNa AdminUser.
    def initialize(change, by:) = (@change, @by = change, by)

    # Its clients, then the new coach, the one who had it, and the owner when CoachNa did it. Nobody hears twice, or of what
    # they did themselves.
    def given(note:)
      [ *@change.people.map { client_given(_1, note) },
        coach_notice(@change.new_coach, "session_assigned", { ar: "تم إسناد حصة إليك", en: "Session assigned to you" }),
        coach_notice(@change.coach, "session_unassigned", { ar: "تم نقل حصتك لمدرب آخر", en: "Session moved to another coach" },
                     suffix: { ar: " · أصبحت مع #{new_name}", en: " · now with #{new_name}" }),
        owner_given ].compact
    end

    private

    def session = @change.session
    def branch_name = session.branch.name
    def new_name = @change.new_coach.name
    def old_name = @change.coach&.name
    def time(language) = (@times ||= {})[language] ||= SessionTimeText.format(session.starts_at, language)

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
                 # The worker checks these when it sends: a session changed again since isn't announced.
                 whatsapp: { recipient: to, template: "session_coach_changed", slotId: session.id, startsAt: session.starts_at.iso8601(3),
                             coachId: (@change.new_coach.id unless @change.new_coach.is_owner), data: facts },
                 email: email(client, "session_coach_changed", facts))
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

      Notice.new(to: { type: "provider", id: person.id }, type: type, title: title, body: %i[ar en].to_h { [ _1, "#{SessionCoachPush.line(session, _1)}#{suffix[_1]}" ] },
                 data: { screen: "provider_sessions", slotId: session.id, coachId: coach_id }, whatsapp: nil, email: nil)
    end
  end
end
