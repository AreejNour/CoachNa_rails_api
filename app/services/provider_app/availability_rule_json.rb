module ProviderApp
  # Serialises an AvailabilityRule to a camelCase hash for the API response.
  module AvailabilityRuleJson
    def self.call(rule)
      {
        id:        rule.id,
        branchId:  rule.branch_id,
        coachId:   rule.coach_id,
        kind:      rule.kind,
        weekday:   rule.weekday,
        startTime: rule.start_time.strftime("%H:%M"),
        endTime:   rule.end_time.strftime("%H:%M"),
        audience:  rule.audience,
        capacity:  rule.capacity,
        note:      rule.note,
        published: rule.published
      }
    end
  end
end
