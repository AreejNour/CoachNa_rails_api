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
        published: rule.published,
        # A4: the academy-wide time this one is the copy of at its branch; nil for a time of its branch only.
        timetableId: rule.timetable_id,
        **PlaceFacts.json(rule), # wholePlace, covered (D1)
        **open_json(rule)
      }
    end

    # C: what the time allows. `kind`, `audience` and `capacity` above stay for older readers (group
    # when group is allowed, mixed when allowed else the first audience, the group's seats for clients).
    def self.open_json(rule)
      { kinds: rule.kinds, audiences: rule.audiences, atOnce: rule.at_once, groupSize: rule.group_size, **set_json(rule) }
    end

    # Sets: the set this time is a session of and its place there; both nil for a time with one session (and before 0136).
    def self.set_json(rule)
      set_id, set_place = rule.is_a?(ActiveRecord::Base) ? SessionSets.of(rule) : [ rule.set_id, rule.set_place ]
      { setId: set_id, setPlace: set_place }
    end
    private_class_method :set_json
    private_class_method :open_json
  end
end
