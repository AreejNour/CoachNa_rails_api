module AdminHelper
  # Maps a domain status string to a pill colour used across the admin views.
  PILL_KINDS = {
    # coach statuses
    "pending_review" => "warn", "changes_requested" => "warn",
    "approved" => "ok", "suspended" => "danger", "deactivated" => "muted",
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

  PROVIDER_DOCUMENT_LABELS = { "id_front" => "ID front", "id_back" => "ID back", "certification" => "Certification",
                               "commercial_registration" => "Commercial registration" }.freeze

  # "ID front", or "Certification — CPR (Red Crescent)" leaving out a blank name or issuer.
  def provider_document_label(document)
    label = PROVIDER_DOCUMENT_LABELS.fetch(document.kind.to_s, document.kind.to_s.humanize)
    label += " — #{document.name}" if document.name.present?
    label += " (#{document.issuer})" if document.issuer.present?
    label
  end

  # Renders a coloured status badge, e.g. <%= status_pill(coach.status) %>.
  def status_pill(status)
    return "—".html_safe if status.blank?
    kind = PILL_KINDS[status.to_s] || "muted"
    content_tag(:span, status_label(status), class: "pill #{kind}")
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

  # "Dec 01, 2026 00:00 – Jan 01, 2027 00:00" in Cairo time, with "now" / "no end" for an open end.
  def promo_dates(code)
    fmt = ->(t) { t&.in_time_zone(PromoCode::TIME_ZONE)&.strftime("%b %d, %Y %H:%M") }
    return "Any time" if code.starts_at.nil? && code.ends_at.nil?

    "#{fmt.(code.starts_at) || 'now'} – #{fmt.(code.ends_at) || 'no end'}"
  end

  # "What for" cell of a payment: coach · package (linked to the subscription), Gym, or Order.
  def payment_purpose(payment)
    return "Order" if payment.purpose == "order"
    return "—" unless payment.purpose == "subscription"

    sub = payment.subscription
    return "Subscription" unless sub

    label = if sub.partner_type == "gym"
      "Gym"
    else
      [ sub.coach&.full_name, sub.coach_package&.name ].compact.join(" · ").presence || "Subscription"
    end
    link_to(label, admin_subscription_path(sub))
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

  # Items waiting in each admin queue ({ coaches:, providers:, reviews:, support: }), counted once per
  # request; the sidebar badges and the Overview cards share it.
  def admin_attention_counts
    @admin_attention_counts ||= Admin::OverviewStats.attention_counts
  end

  # Tickets waiting for support, for the sidebar badge.
  def support_open_count
    admin_attention_counts[:support]
  end

  # "Good morning" / "Good afternoon" / "Good evening" for a Cairo time (before 12, before 17, later).
  def admin_greeting(time)
    hour = time.in_time_zone(PromoCode::TIME_ZONE).hour
    return "Good morning" if hour < 12
    return "Good afternoon" if hour < 17

    "Good evening"
  end

  # Marks the sidebar link for `section` active when it matches the current controller.
  def admin_nav_active?(section)
    controller_name == section.to_s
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
