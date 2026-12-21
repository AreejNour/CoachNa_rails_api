module ProviderApp
  # Serialises an AvailabilityRule to a camelCase hash for the API response.
  module AvailabilityRuleJson
    # `next_booked`: places booked in the rule's next session (the weekly list passes it). The app gets the sport's key: from
    # `sport_keys` (id => key) when given, for a WeeklyTimesDto::WeeklyTime, else from the rule's loaded sport.
    def self.call(rule, next_booked: nil, sport_keys: nil)
      {
        id:        rule.id,
        branchId:  rule.branch_id,
        coachId:   rule.coach_id,
        kind:      rule.kind,
        weekday:   rule.weekday,
        startTime: rule.start_time.strftime("%H:%M"),
        endTime:   rule.end_time.strftime("%H:%M"),
        audience:  rule.audience,
        sport:     sport_keys ? sport_keys[rule.sport_id] : rule.sport_key,
        capacity:  rule.capacity,
        memberSeats: rule.member_seats,
        nextBooked: next_booked.to_i,
        note:      rule.note,
        published: rule.published
      }
    end
  end
end
