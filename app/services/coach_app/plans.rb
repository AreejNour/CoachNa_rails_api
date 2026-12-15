module CoachApp
  # Coach plan authoring against the shared DB. A coach reaches only their own clients' plans
  # (through their subscriptions). `publish!` replicates Node's publishPlan transactionally:
  # version bump, previous published → replaced, subscription → active, the chat opened, and a `plan_ready`
  # client notification row — so a Rails-published plan reads back identically through Node.
  module Plans
    PUBLISHABLE = %w[awaiting_plan active].freeze

    # The plan the coach is authoring: their draft if any, else the published one, else the most
    # recent version (so editing a past plan is possible). Nil when none exists yet.
    def self.show(coach, subscription_id)
      subscription = find_subscription!(coach, subscription_id)
      plan = Plan.find_by(subscription_id: subscription.id, status: "draft") ||
             Plan.find_by(subscription_id: subscription.id, status: "published") ||
             Plan.where(subscription_id: subscription.id).order(version: :desc).first
      plan && PlanJson.call(plan)
    end

    # The plan the client currently sees (published), regardless of any draft. Nil when none.
    def self.published(coach, subscription_id)
      plan = published_plan!(coach, subscription_id)
      plan && PlanJson.call(plan)
    end

    # Viewer URL for the published plan's PDF; 404 when there is no published plan or no PDF.
    def self.pdf_link(coach, subscription_id)
      plan = published_plan!(coach, subscription_id)
      raise ApiError.new(404, "no pdf") unless plan&.source_pdf_key.present?

      PlanPdfLink.url(plan)
    end

    # Upsert the subscription's single draft (not visible to the client), replacing its contents.
    # `source_pdf_key` marks an import: the plan now matches that PDF. Without it a new draft
    # inherits the published plan's PDF and an existing draft keeps its own; either way the plan
    # is flagged outdated when its content no longer fingerprints to the PDF's.
    def self.save_draft!(coach, subscription_id, attrs, source_pdf_key: nil)
      subscription = find_subscription!(coach, subscription_id)
      # A former client keeps the plan they had.
      raise ApiError.new(409, "subscription not ready for a plan") if Subscriptions.former?(subscription)

      input = PlanInput.validate(attrs, Foods.visible_by_id(coach))
      fingerprint = PlanFingerprint.call(input[:options])

      plan = Plan.transaction do
        draft = Plan.find_by(subscription_id: subscription.id, status: "draft")
        if draft
          draft.plan_options.delete_all # DB cascade clears meals + components
        else
          draft = Plan.new(subscription_id: subscription.id, version: next_version(subscription.id),
                           status: "draft")
          inherit_pdf!(draft, Plan.find_by(subscription_id: subscription.id, status: "published"))
        end
        if source_pdf_key
          draft.source_pdf_key = source_pdf_key
          draft.source_pdf_fingerprint = fingerprint
        end
        draft.notes = input[:notes]
        draft.pdf_outdated = outdated?(draft, fingerprint)
        draft.save!
        insert_tree!(draft, input[:options])
        draft
      end
      PlanJson.call(plan.reload) # a draft saved before still has its old options loaded (as none)
    end

    # Publish a plan for the subscription (mirrors Node's publishPlan).
    def self.publish!(coach, subscription_id, attrs)
      subscription = find_subscription!(coach, subscription_id)
      input = PlanInput.validate(attrs, Foods.visible_by_id(coach))
      if flagged?(input)
        raise ApiError.new(409, "plan has unchecked lines")
      end
      sizes = Portions.sizes_for(coach)
      fingerprint = PlanFingerprint.call(input[:options])
      now = Time.current

      plan = Plan.transaction do
        sub = Subscription.lock.find(subscription.id)
        unless PUBLISHABLE.include?(sub.status) && sub.ends_at > now
          raise ApiError.new(409, "subscription not ready for a plan")
        end

        draft = Plan.find_by(subscription_id: sub.id, status: "draft")
        current = Plan.find_by(subscription_id: sub.id, status: "published")
        draft&.delete
        version = next_version(sub.id)
        Plan.where(subscription_id: sub.id, status: "published").update_all(status: "replaced")
        published = Plan.new(subscription_id: sub.id, version: version, status: "published",
                             notes: input[:notes], published_at: now)
        inherit_pdf!(published, draft || current)
        published.pdf_outdated = outdated?(published, fingerprint)
        published.save!
        insert_tree!(published, input[:options], sizes)
        sub.update!(status: "active")
        Conversation.open_nutrition!(sub)
        notify_plan_ready!(sub, coach, published, version)
        published
      end
      PlanJson.call(plan)
    end

    def self.find_subscription!(coach, subscription_id)
      Subscriptions.visible_to_coach(coach).find_by(id: subscription_id) ||
        raise(ApiError.new(404, "client not found"))
    end
    private_class_method :find_subscription!

    def self.published_plan!(coach, subscription_id)
      subscription = find_subscription!(coach, subscription_id)
      Plan.find_by(subscription_id: subscription.id, status: "published")
    end
    private_class_method :published_plan!

    def self.inherit_pdf!(plan, from)
      return unless from

      plan.source_pdf_key = from.source_pdf_key
      plan.source_pdf_fingerprint = from.source_pdf_fingerprint
    end
    private_class_method :inherit_pdf!

    def self.outdated?(plan, fingerprint)
      plan.source_pdf_key.present? && plan.source_pdf_fingerprint != fingerprint
    end
    private_class_method :outdated?

    def self.next_version(subscription_id)
      (Plan.where(subscription_id: subscription_id).maximum(:version) || 0) + 1
    end
    private_class_method :next_version

    def self.insert_tree!(plan, options, sizes = nil)
      options.each_with_index do |opt, oi|
        option = PlanOption.create!(plan_id: plan.id, position: oi + 1, label: opt[:label], notes: opt[:notes])
        opt[:meals].each do |meal|
          row = PlanMeal.create!(
            plan_option_id: option.id,
            slot: meal[:slot],
            position: meal[:position],
            title: meal[:title],
            notes: meal[:notes],
          )
          meal[:components].each_with_index do |c, ci|
            PlanMealComponent.create!(
              plan_meal_id: row.id,
              position: ci + 1,
              kind: c[:kind],
              food_id: c[:food_id],
              quantity: c[:quantity],
              unit: c[:unit],
              preparation: c[:preparation],
              macro: c[:macro],
              macro_grams: snapshot_grams(c, sizes),
              portion_group: c[:portion_group],
              portion_count: c[:portion_count],
              free_text: c[:free_text],
              import_flag: c[:import_flag],
            )
          end
        end
      end
    end
    private_class_method :insert_tree!

    # Publish freezes portion targets (so later size changes don't move a published plan);
    # drafts (sizes nil) leave them null and track the coach's current sizes.
    def self.snapshot_grams(component, sizes)
      return component[:macro_grams] unless component[:kind] == "portion"
      return nil unless sizes

      grams = Portions.target_grams(component[:portion_group], component[:portion_count], sizes)
      grams && format("%.2f", grams)
    end
    private_class_method :snapshot_grams

    def self.flagged?(input)
      input[:options].any? { |o| o[:meals].any? { |m| m[:components].any? { |c| c[:import_flag] } } }
    end
    private_class_method :flagged?

    # The push and its in-app row, as Node's publishPlan writes them, plus the verified-email notice.
    def self.notify_plan_ready!(subscription, coach, plan, version)
      first = version == 1
      name = coach.full_name
      Outbox.push!(
        payload: {
          recipient: { type: "client", id: subscription.client_id },
          title: first ? { "ar" => "خطتك جاهزة", "en" => "Your plan is ready" }
                       : { "ar" => "تم تحديث خطتك", "en" => "Your plan was updated" },
          body: first ? { "ar" => "نشر #{name} خطتك. افتحها لترى وجبات اليوم.",
                          "en" => "#{name} published your plan. Open it to see today's meals." }
                      : { "ar" => "نشر #{name} نسخة جديدة من خطتك.",
                          "en" => "#{name} published a new version of your plan." },
          data: { screen: "plan", subscriptionId: subscription.id, planId: plan.id }
        },
        type: "plan_ready"
      )
      email_plan_ready!(subscription.client, name, version)
    end

    # Only to a verified address; Node renders the plan_ready template.
    def self.email_plan_ready!(client, coach_name, version)
      return if client.email_verified_at.blank? || client.email.blank?

      Outbox.enqueue_and_publish_after_commit!(
        kind: "email",
        payload: { to: client.email, template: "plan_ready", firstName: client.full_name.to_s.split.first,
                   data: { coachName: coach_name, version: version.to_s } }.compact
      )
    end
    private_class_method :email_plan_ready!
    private_class_method :notify_plan_ready!
  end
end
