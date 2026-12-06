module CoachApp
  # Queue messages (push and email) for a coach's application events. Call inside the
  # transaction that makes the change: the rows commit with it and publish after the commit.
  module CoachEvents
    PUSH = {
      approved: {
        title: { "ar" => "تمت الموافقة على حسابك", "en" => "You're approved" },
        body: { "ar" => "يمكنك الآن البدء في استقبال العملاء.", "en" => "You can now start taking clients." },
        screen: "coach_home"
      },
      needs_changes: {
        title: { "ar" => "طلبك يحتاج إلى تعديلات", "en" => "Your application needs changes" },
        body: { "ar" => "افتح التطبيق لمعرفة التعديلات المطلوبة.", "en" => "Open the app to see what to change." },
        screen: "coach_needs_changes"
      },
      rejected: {
        title: { "ar" => "تم رفض طلبك", "en" => "Your application was declined" },
        body: { "ar" => "افتح التطبيق لمعرفة السبب", "en" => "Open the app to see why." },
        screen: "coach_status"
      },
      suspended: {
        title: { "ar" => "تم إيقاف حسابك مؤقتًا", "en" => "Your account is suspended" },
        body: { "ar" => "افتح التطبيق لمعرفة السبب", "en" => "Open the app to see why." },
        screen: "coach_status"
      },
      reactivated: {
        title: { "ar" => "تم تفعيل حسابك مجددًا", "en" => "Your account is active again" },
        body: { "ar" => "يمكنك استقبال العملاء مرة أخرى", "en" => "You can take clients again." },
        screen: "coach_home"
      },
      deactivated: {
        title: { "ar" => "تم إلغاء تفعيل حسابك", "en" => "Your account was deactivated" },
        body: { "ar" => "افتح التطبيق لمعرفة السبب", "en" => "Open the app to see why." },
        screen: "coach_status"
      }
    }.freeze

    def self.push_coach!(coach, event)
      spec = PUSH.fetch(event)
      Outbox.enqueue_and_publish_after_commit!(
        kind: "push",
        payload: { recipient: { type: "coach", id: coach.id }, title: spec[:title], body: spec[:body],
                   data: { screen: spec[:screen] } }
      )
    end

    # Same payload as Node's newReviewPush (chat-pushes.ts): the client's name and the star count.
    def self.new_review_push!(review)
      name = review.client.full_name
      rating = review.rating
      Outbox.enqueue_and_publish_after_commit!(
        kind: "push",
        payload: { recipient: { type: "coach", id: review.coach_id },
                   title: { "ar" => "تقييم جديد", "en" => "New review" },
                   body: { "en" => "#{name} left you a #{rating}-star review", "ar" => "#{name} قيّمك #{rating} نجوم" },
                   data: { screen: "reviews" } }
      )
    end

    # The team asked for one of the coach's documents again. Always sent (not a preference).
    def self.document_needs_replacement_push!(coach)
      Outbox.enqueue_and_publish_after_commit!(
        kind: "push",
        payload: { recipient: { type: "coach", id: coach.id },
                   title: { "ar" => "مستند يحتاج إلى استبدال", "en" => "A document needs replacing" },
                   body: { "ar" => "افتح التطبيق لمعرفة المستند والسبب.", "en" => "Open the app to see which one and why." },
                   data: { screen: "coach_documents" } }
      )
    end

    # Skipped, with a log line naming only the coach id, when the coach has no email.
    def self.email_coach!(coach, template, reason: nil)
      if coach.email.blank?
        Rails.logger.info("[coach_events] no email for coach #{coach.id}; skipped #{template}")
        return nil
      end

      data = { firstName: coach.full_name.to_s.split.first }
      data[:reason] = reason if reason
      Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: { to: coach.email, template: template, data: data })
    end
  end
end
