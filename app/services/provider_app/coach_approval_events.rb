module ProviderApp
  # Tells an academy's owner about CoachNa's decision on one of their coaches: one notification, and one email when
  # they have an address. Call inside the transaction that decides. The words avoid "he" and "she".
  module CoachApprovalEvents
    CARD = {
      "lifeguard" => { ar: "بطاقة المنقذ", en: "lifeguard card" },
      "swim_instructor" => { ar: "بطاقة مدرب السباحة", en: "swim instructor card" }
    }.freeze

    class << self
      def approved!(coach)
        tell!(coach, { ar: "تمت الموافقة على #{coach.name}", en: "#{coach.name} is approved" }, approved_body(coach))
      end

      def rejected!(coach, reason)
        tell!(coach, { ar: "مطلوب تعديل: #{coach.name}", en: "#{coach.name} needs a change" }, { ar: reason, en: reason }, fix: true)
      end

      # An approved coach's last card: their swimming sessions open too.
      def cards_ready!(coach)
        tell!(coach, { ar: "حصص السباحة مع #{coach.name} متاحة الآن", en: "#{coach.name} can now take swimming clients" },
              { ar: "تمت الموافقة على البطاقتين.", en: "Both cards are approved." })
      end

      def card_rejected!(coach, card)
        tell!(coach, { ar: "#{coach.name}: #{CARD[card.kind][:ar]} تحتاج إلى تعديل", en: "#{coach.name}: the #{CARD[card.kind][:en]} needs a change" },
              { ar: card.rejection_reason, en: card.rejection_reason }, fix: true)
      end

      private

      def approved_body(coach)
        provider = coach.provider
        if provider.status != "approved"
          { ar: "سيرى العملاء الحصص بعد الموافقة على الأكاديمية أيضًا.", en: "Clients will see the sessions once your academy is approved too." }
        elsif provider.availability_rules.where(published: true, coach_id: coach.is_owner ? [ nil, coach.id ] : coach.id).none?
          { ar: "أضف المواعيد الأسبوعية ليتمكن العملاء من الحجز.", en: "Add weekly times so clients can book." }
        else
          gaps = Admin::ProviderGoLive.missing(provider)
          return { ar: "يمكن للعملاء الحجز الآن.", en: "Clients can book now." } if gaps.empty?

          { ar: "ما زال ينقص شيء ليجدك العملاء. افتح التطبيق لمعرفته.", en: "Something is still missing before clients can find you. Open the app to see it." }
        end
      end

      def tell!(coach, title, body, fix: false)
        owner = coach.provider.owner
        return if owner.nil?

        CoachApp::Outbox.push!(
          payload: { recipient: { type: "provider", id: owner.id }, title: title, body: body, data: { screen: "provider_coach", coachId: coach.id } },
          type: "coach_status"
        )
        return Rails.logger.info("[coach_approval] no email for gym user #{owner.id}") if owner.email.blank?

        data = { firstName: owner.name.to_s.split.first, titleAr: title[:ar], titleEn: title[:en], bodyAr: body[:ar], bodyEn: body[:en], fix: fix }
        CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: { to: owner.email, template: "academy_coach_update", data: data })
      end
    end
  end
end
