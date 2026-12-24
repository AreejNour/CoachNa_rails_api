module Admin
  # A3: where an academy's coach stands with the team, now that approval no longer waits for documents (the academy holds one
  # set per sport instead). Used on the coach's page and the provider page.
  module CoachReviewHelper
    REVIEW_PILLS = { "approved" => [ "check", "Approved", "ok" ], "rejected" => [ "x", "Rejected", "danger" ] }.freeze

    def coach_review_pill(coach)
      icon, label, kind = REVIEW_PILLS.fetch(coach.approval_status) { [ "clock", "Waiting for you", "warn" ] }
      content_tag(:span, safe_join([ admin_icon(icon), label ]), class: "pill #{kind}")
    end

    # "Swimming: open to clients" / "Swimming: waiting for one approved set", with its icon. `approved`: the academy's mark.
    def academy_set_line(sport, approved)
      icon, words = approved ? [ "check", "open to clients" ] : [ "clock", "waiting for one approved set" ]
      safe_join([ admin_icon(icon), " #{sport_name(sport)}: #{words}" ])
    end
  end
end
