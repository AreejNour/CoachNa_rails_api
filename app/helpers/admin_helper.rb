module AdminHelper
  # Who gives a weekly time or a session: its coach. With none: "No coach yet" at an academy (A4: the academy will choose),
  # and at a private coach's the coach, who is its owner. The owner's name is read once a page (index_gym_users_on_provider_id).
  def coach_or_owner_name(coach, provider)
    return coach.name if coach
    return "No coach yet" if provider.nil? || provider.kind == "academy"

    (@owner_names ||= {}).fetch(provider.id) { @owner_names[provider.id] = provider.gym_users.owner.pick(:name) } || "No coach yet"
  end

  # Maps a domain status string to a pill colour used across the admin views.
  PILL_KINDS = {
    # coach statuses
    "pending_review" => "warn", "changes_requested" => "warn",
    "approved" => "ok", "suspended" => "danger", "deactivated" => "muted", "deleted" => "muted", "deleted_by_client" => "muted",
    # review / subscription / payment statuses
    "pending" => "warn", "pending_payment" => "warn", "trialing" => "warn",
    "awaiting_questionnaire" => "warn", "awaiting_plan" => "warn", "checkout_open" => "muted",
    "active" => "ok", "paid" => "ok",
    "rejected" => "danger", "past_due" => "danger", "failed" => "danger",
    "payment_failed" => "danger",
    "canceled" => "muted", "cancelled" => "muted", "ended" => "muted",
    "expired" => "muted", "refunded" => "muted", "partly_refunded" => "warn",
    # coach document review statuses
    "in_review" => "warn", "needs_replacement" => "danger",
    # support ticket statuses
    "open" => "warn", "in_progress" => "warn", "answered" => "ok", "resolved" => "ok", "closed" => "muted"
  }.freeze

  SUPPORT_TOPICS = {
    "payment" => "Payment & refunds", "subscription" => "Subscription", "coach_or_client" => "Coach or client",
    "app" => "App problem", "other" => "Other"
  }.freeze

  # Statuses whose humanized name would mislead.
  STATUS_LABELS = {
    "checkout_open" => "Card form opened, not paid",
    "deleted" => "Deleted by its owner",
    "deleted_by_client" => "Deleted by the client",
    "answered" => "Waiting for user"
  }.freeze

  # The words shown for a status, e.g. "Pending payment".
  def status_label(status)
    STATUS_LABELS[status.to_s] || status.to_s.humanize
  end

  PROVIDER_KIND_LABELS = { "gym" => "Gym", "trainer" => "Private coach", "academy" => "Academy" }.freeze

  # "Private coach", "Academy" or "Gym" — admin wording for a provider's kind.
  def provider_kind_label(provider)
    PROVIDER_KIND_LABELS.fetch(provider.kind.to_s, "Provider")
  end

  FEATURES = {
    "academies" => { name: "Academies", line: "Browsing, booking and academy sign-up", icon: "users" },
    "private_coaches" => { name: "Private coaches", line: "Browsing, booking and coach sign-up", icon: "user" },
    "gyms" => { name: "Gyms", line: "Gym list and memberships", icon: "dumbbell" },
    "nutrition" => { name: "Nutrition", line: "Nutrition coaches, plans and sign-up", icon: "leaf" },
    "meal_calcs" => { name: "Meal calculations", line: "Meal logging, calories, my day and weight", icon: "sliders" },
    "healthy_food" => { name: "Healthy food", line: "The Healthy food row on the client app's Home", icon: "box" }
  }.freeze

  def feature_name(key) = FEATURES.fetch(key)[:name]

  PROVIDER_DOCUMENT_LABELS = { "id_front" => "ID front", "id_back" => "ID back", "certification" => "Certification",
                               "commercial_registration" => "Commercial registration" }.freeze

  # "ID front", or "Certification — CPR (Red Crescent)" leaving out a blank name or issuer.
  def provider_document_label(document)
    label = PROVIDER_DOCUMENT_LABELS.fetch(document.kind.to_s, document.kind.to_s.humanize)
    label += " — #{document.name}" if document.name.present?
    label += " (#{document.issuer})" if document.issuer.present?
    label
  end

  POOL_FEATURE_LABELS = { "heated" => "Heated", "children" => "Children's pool", "m25" => "25 metres", "m50" => "50 metres",
                          "changing_rooms" => "Changing rooms", "showers" => "Showers", "step_free" => "Step-free access" }.freeze

  # "Heated, Showers · 29 degrees", or nil when nothing was said.
  def pool_line(branch)
    [ branch.pool_features.filter_map { POOL_FEATURE_LABELS[_1] }.join(", ").presence, branch.pool_note ].compact.join(" · ").presence
  end

  # A file's status, with its icon.
  SPORT_FILE_PILLS = { "waiting" => [ "clock", "Waiting", "warn" ], "approved" => [ "check", "Approved", "ok" ], "rejected" => [ "x", "Rejected", "danger" ] }.freeze
  def sport_file_pill(file)
    icon, label, kind = SPORT_FILE_PILLS.fetch(file.status)
    content_tag(:span, safe_join([ admin_icon(icon), label ]), class: "pill #{kind}")
  end

  def sport_document_seen_by(document)
    document.show_to_clients ? safe_join([ admin_icon("eye"), " Clients see it" ]) : safe_join([ admin_icon("lock"), " Only our team" ])
  end

  # Renders a coloured status badge, e.g. <%= status_pill(coach.status) %>.
  def status_pill(status)
    return "—".html_safe if status.blank?
    kind = PILL_KINDS[status.to_s] || "muted"
    content_tag(:span, status_label(status), class: "pill #{kind}")
  end

  # End of a refund form's onsubmit, after the confirm: the button can't be pressed again while Paymob answers.
  def refund_submit_lock_js
    "var b=this.querySelector('[type=submit]');b.disabled=true;b.textContent='Refunding…';return true"
  end

  # Flags a paid payment that bought nothing (the seat was gone, the subscription couldn't start...): an admin
  # refunds it from the Money page.
  def refund_needed_pill
    content_tag(:span, "Refund needed", class: "pill danger")
  end

  # Quick book link: how a booking was bought, from its subscription's source. On the place's booking link, or in the app.
  def source_pill(source)
    return content_tag(:span, safe_join([ admin_icon("link"), "Via link" ]), class: "pill ok", title: "Bought on the place's booking link") if source == "booking_link"

    content_tag(:span, safe_join([ admin_icon("phone"), "App" ]), class: "pill muted", title: "Bought in the Tamareeno app")
  end

  # The client may have paid twice (the bank confirmed the first payment late). Nothing is refunded by itself.
  def possible_double_pill
    content_tag(:span, "Possible double payment", class: "pill warn")
  end

  # Piastres as "EGP 1,234.50"; negative amounts keep their sign.
  def egp(piastres)
    number_to_currency(piastres / 100.0, unit: "EGP ", precision: 2, negative_format: "-%u%n")
  end

  # A promo code's discount, e.g. "30% (max EGP 200.00)" or "EGP 100.00".
  def promo_discount_label(code)
    return egp(code.value) if code.fixed?

    label = "#{code.value}%"
    label += " (max #{egp(code.max_discount_piastres)})" if code.max_discount_piastres
    label
  end

  PROMO_SERVICE_LABELS = { "nutrition" => "Nutrition plans",
                           "training" => "Training (academies and private coaches)",
                           "all" => "Both" }.freeze

  # What a promo code works on.
  def promo_service_label(code)
    PROMO_SERVICE_LABELS[code.applies_to]
  end

  # "Dec 01, 2026 00:00 – Jan 01, 2027 00:00" in Cairo time, with "now" / "no end" for an open end.
  def promo_dates(code)
    fmt = ->(t) { t&.in_time_zone(PromoCode::TIME_ZONE)&.strftime("%b %d, %Y %H:%M") }
    return "Any time" if code.starts_at.nil? && code.ends_at.nil?

    "#{fmt.(code.starts_at) || 'now'} – #{fmt.(code.ends_at) || 'no end'}"
  end

  # "What for" cell of a payment: coach · package (linked to the subscription), Gym, Single session, or Order.
  def payment_purpose(payment)
    return "Order" if payment.purpose == "order"
    return "Group booking" if payment.purpose == "group"
    return "—" unless payment.purpose == "subscription"

    sub = payment.subscription
    return "Subscription" unless sub

    # Training bookings have no coach page to open: a single session has no package at all.
    return (sub.provider_package_id.nil? ? "Single session" : "Training package") if sub.partner_type == "training"

    return "Gym" if sub.partner_type == "gym"

    label = [ sub.coach&.full_name, sub.coach_package&.name ].compact.join(" · ").presence || "Subscription"
    link_to(label, admin_subscription_path(sub))
  end

  # What a support ticket is about. Only a coach's subscription has its own page; a training or gym one is on
  # its client's page, with their payments.
  def support_subscription_link(sub)
    return link_to("Subscription", admin_subscription_path(sub)) if sub.partner_type == "coach"

    kind = { "training" => "Training", "gym" => "Gym" }.fetch(sub.partner_type, "Subscription")
    kind = [ kind, Provider.find_by(id: sub.provider_id)&.name ].compact.join(" · ")
    safe_join([ kind, " · ", link_to("Client", admin_client_path(sub.client_id)) ])
  end

  # Value shown in the "All Paymob data" block. For any non-card payment the source pan (the wallet phone
  # number) is masked to its last 4, in the nested ("source_data" => {"pan"}) and flat ("source_data.pan",
  # "source_data_pan") shapes.
  def payment_detail_value(payment, key, value)
    if payment_pan_sensitive?(payment)
      if key == "source_data" && value.is_a?(Hash) && value["pan"].present?
        value = value.merge("pan" => mask_pan(value["pan"]))
      elsif %w[source_data.pan source_data_pan].include?(key) && value.present?
        value = mask_pan(value)
      end
    end
    value.is_a?(Hash) || value.is_a?(Array) ? value.to_json : value.to_s
  end

  def payment_pan_sensitive?(payment)
    return true unless payment[:method] == "card"

    d = payment.provider_details.is_a?(Hash) ? payment.provider_details : {}
    type = d.dig("source_data", "type") if d["source_data"].is_a?(Hash)
    type ||= d["source_data.type"] || d["source_data_type"]
    type.present? && type.to_s.downcase != "card"
  end

  def mask_pan(pan)
    "•••• #{pan.to_s.last(4)}"
  end

  # Piastres as the refund form's EGP value, e.g. "200.00".
  def egp_input(piastres)
    format("%.2f", piastres / 100.0)
  end

  # "28 Nov 2026 16:02" in Cairo time; "—" when there is no time.
  def cairo_time(time)
    return "—" if time.nil?

    time.in_time_zone(PromoCode::TIME_ZONE).strftime("%d %b %Y %H:%M")
  end

  # Active / Inactive / Expired badge for a promo code.
  def home_banner_status_pill(status)
    css = { "live" => "ok", "scheduled" => "warn", "hidden" => "danger" }.fetch(status, "muted")
    label = status == "hidden" ? "Hidden: target not approved" : status.capitalize
    content_tag(:span, label, class: "pill #{css}")
  end

  # "Woman · 8 years · Arabic, English", or "—" when nothing is set.
  def coach_details_line(user)
    years = ProviderApp::CoachDetails.experience_years(user)
    [ { "female" => "Woman", "male" => "Man" }[user.gender], (pluralize(years, "year") if years),
      user.languages.map(&:humanize).join(", ").presence ].compact.join(" · ").presence || "—"
  end

  # "Martial arts": a sport's English name from the sports table, for a Sport or its key. Keys are looked up in every sport,
  # read once per page; a key not in the table is shown as it is.
  def sport_name(sport)
    return sport.name_en if sport.is_a?(Sport)

    (@admin_sports_by_key ||= Sport.all.index_by(&:key))[sport.to_s]&.name_en || sport.to_s
  end

  # "From 1 Jun 2026, 09:00 · until 30 Jun 2026, 23:59" in Cairo time, or "Always".
  def home_banner_dates(banner)
    fmt = ->(t) { t.in_time_zone(HomeBanner::TIME_ZONE).strftime("%-d %b %Y, %H:%M") }
    parts = []
    parts << "From #{fmt.(banner.starts_at)}" if banner.starts_at
    parts << "until #{fmt.(banner.ends_at)}" if banner.ends_at
    parts.any? ? parts.join(" · ") : "Always"
  end

  def promo_status_pill(code)
    if !code.active
      content_tag(:span, "Inactive", class: "pill muted")
    elsif code.expired?
      content_tag(:span, "Expired", class: "pill muted")
    else
      content_tag(:span, "Active", class: "pill ok")
    end
  end

  # Whole years from a date of birth to today; nil when no DOB is on file.
  def age_from(date_of_birth)
    return nil if date_of_birth.blank?

    today = Date.current
    age = today.year - date_of_birth.year
    age -= 1 if today < date_of_birth + age.years
    age
  end

  # "Payment & refunds" for a support ticket's topic.
  def support_topic_label(topic)
    SUPPORT_TOPICS[topic.to_s] || topic.to_s.humanize
  end

  # A branch's opening hours in words: "Sat 08:00 – 22:00, Sun 10:00 – 02:00". Older rows may hold other shapes.
  def opening_hours_label(hours)
    return hours.to_s unless hours.is_a?(Hash)

    %w[sat sun mon tue wed thu fri].filter_map do |day|
      open, close = hours[day].is_a?(Hash) ? hours[day].values_at("open", "close") : nil
      "#{day.humanize} #{open} – #{close}" if open && close
    end.join(", ").presence || hours.to_json
  end

  # Items waiting in each admin queue ({ coaches:, providers:, reviews:, support: }), counted once per
  # request; the sidebar badges and the Overview cards share it.
  def admin_attention_counts
    @admin_attention_counts ||= Admin::OverviewStats.attention_counts
  end

  # "Good morning" / "Good afternoon" / "Good evening" for a Cairo time (before 12, before 17, later).
  def admin_greeting(time)
    hour = time.in_time_zone(PromoCode::TIME_ZONE).hour
    return "Good morning" if hour < 12
    return "Good afternoon" if hour < 17

    "Good evening"
  end

  # The sidebar: [group label (nil for none), [[section, label, path helper, icon]]]. A section with
  # an admin_attention_counts key gets a count badge.
  ADMIN_NAV = [
    [ nil, [ [ :overview, "Overview", :admin_root_path, "home" ] ] ],
    [ "People", [ [ :coaches, "Coaches", :admin_coaches_path, "users" ],
                  [ :providers, "Providers", :admin_providers_path, "dumbbell" ],
                  [ :coach_approvals, "Coach approvals", :admin_coach_approvals_path, "users" ],
                  [ :clients, "Clients", :admin_clients_path, "user" ] ] ],
    [ "Activity", [ [ :bookings, "Bookings", :admin_bookings_path, "doc" ],
                    [ :group_purchases, "Group purchases", :admin_group_purchases_path, "users" ],
                    [ :provider_chats, "Chats", :admin_provider_chats_path, "chat" ],
                    [ :provider_reviews, "Reviews", :admin_provider_reviews_path, "star" ],
                    [ :reports, "Reports", :admin_reports_path, "flag" ],
                    [ :support, "Support", :admin_support_tickets_path, "lifebuoy" ] ] ],
    [ "Money", [ [ :money, "Money", :admin_money_path, "coin" ],
                 [ :promo_codes, "Promo codes", :admin_promo_codes_path, "tag" ] ] ],
    [ "App", [ [ :home_banners, "Home banners", :admin_home_banners_path, "image" ],
               [ :sports, "Sports", :admin_sports_path, "award" ],
               [ :features, "Features", :admin_features_path, "sliders" ] ] ]
  ].freeze

  # Controllers whose pages belong to another controller's nav section.
  NAV_SECTION_FOR = {
    "coach_packages" => :coaches, "coach_questions" => :coaches,
    "provider_branches" => :providers, "provider_coaches" => :providers,
    "provider_packages" => :providers, "provider_schedule" => :providers,
    "payment_refunds" => :money, "training_bookings" => :bookings, "provider_reviews" => :provider_reviews,
    "provider_chats" => :provider_chats,
    "sport_photos" => :sports, "sport_documents" => :sports
  }.freeze

  NAV_LABELS = ADMIN_NAV.flat_map { |_, links| links }.to_h { |section, label, *| [ section, label ] }
                        .merge(sessions: "Log in").freeze

  # The nav section the current page belongs to, e.g. :coaches on a coach's package form.
  def admin_nav_section
    NAV_SECTION_FOR[controller_name] || controller_name.to_sym
  end

  # Marks the sidebar link for `section` active when the current page belongs to it.
  def admin_nav_active?(section)
    admin_nav_section == section.to_sym
  end

  # "<Page> · CoachNa Admin": the view's content_for(:title), else the nav section's name.
  def admin_page_title
    page = content_for(:title).presence || NAV_LABELS[admin_nav_section]
    safe_join([ page, "Tamareeno Admin" ].compact, " · ")
  end

  # An icon from the layout's SVG sprite.
  def admin_icon(name)
    tag.svg(tag.use(href: "#i-#{name}"), class: "i", "aria-hidden": "true")
  end

  # A 1-5 star rating as filled sprite stars (grey for the rest), read out as "N of 5 stars".
  def admin_stars(rating)
    n = rating.to_i.clamp(0, 5)
    stars = Array.new(5) { |i| tag.svg(tag.use(href: "#i-star-fill"), class: "i#{' off' if i >= n}", "aria-hidden": "true") }
    tag.span(safe_join(stars), class: "stars", role: "img", "aria-label": "#{n} of 5 stars")
  end

  # A sport's own icon from the layout's sprite; an icon not in Admin::SportIcons is drawn as award.
  def sport_icon(sport)
    admin_icon("sport-#{Admin::SportIcons.valid?(sport.icon) ? sport.icon : Admin::SportIcons::FALLBACK}")
  end

  # The admin actions available for a coach in its current status, for the shared action menu.
  # Each: { key:, label:, url:, input: nil|:reason|:commission, danger:, confirm: }.
  def coach_actions(coach)
    act = lambda do |key, label, input, danger: false, values: nil|
      { key: key, label: label, url: send("admin_#{key}_coach_path", coach), input: input, danger: danger, confirm: nil, values: values }
    end
    edit = act.(:edit_details, "Edit gender & date of birth", :gender_dob,
                values: { gender: coach.gender, date_of_birth: coach.date_of_birth&.iso8601 })
    resend = coach.email.present? ? [ act.(:send_password_email, "Send set-password email", nil) ] : []
    case coach.status
    when "pending_review"
      [ act.(:approve, "Approve", :commission), act.(:request_changes, "Request changes", :reason), act.(:reject, "Reject", :reason), edit ]
    when "approved"
      [ act.(:suspend, "Suspend", :reason), act.(:deactivate, "Deactivate", :reason, danger: true), edit ] + resend
    when "suspended"
      [ act.(:reactivate, "Reactivate", :reason), act.(:deactivate, "Deactivate", :reason, danger: true), edit ] + resend
    else
      [ edit ]
    end
  end

  # The admin actions available for a client in its current status (none take input).
  def client_actions(client)
    act = lambda do |key, label, danger: false, confirm: nil|
      { key: key, label: label, url: send("admin_#{key}_client_path", client), input: nil, danger: danger, confirm: confirm }
    end
    deactivate = act.(:deactivate, "Deactivate", danger: true, confirm: "Deactivate this client? This cannot be undone.")
    case client.status
    when "active" then [ act.(:suspend, "Suspend"), deactivate ]
    when "suspended" then [ act.(:reactivate, "Reactivate"), deactivate ]
    else []
    end
  end
end
