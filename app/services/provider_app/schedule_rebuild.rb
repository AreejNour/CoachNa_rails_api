module ProviderApp
  # One-off repair: regenerate every published rule's future open slots in Cairo time (and clear
  # unpublished rules' leftover open unbooked ones).
  # Booked future sessions stay (the clients already hold them), but any that sit at a
  # time other than the rule's Cairo start are closed to new bookings (capacity = booked_count)
  # and listed in the output.
  module ScheduleRebuild
    def self.call(io: $stdout)
      zone   = ProviderApp::ScheduleTime::ZONE
      rules  = AvailabilityRule.where(published: true).includes(:provider)
      booked = []

      # An unpublished rule should have no upcoming open sessions; clear any left behind.
      AvailabilityRule.where(published: false).find_each do |rule|
        ProviderApp::SlotGenerator.purge_future_open(rule)
      end

      rules.find_each do |rule|
        ActiveRecord::Base.transaction do
          ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
          ProviderApp::SlotGenerator.materialize_rule(rule)
        end
        want = rule.start_time.strftime("%H:%M")
        rule.session_slots.upcoming.where("booked_count > 0").includes(:provider).each do |s|
          next if s.rescheduled_at # moved on purpose, not off the rule by mistake
          next if s.starts_at.in_time_zone(zone).strftime("%H:%M") == want
          original = s.capacity
          s.update_columns(capacity: s.booked_count) if s.capacity != s.booked_count
          booked << [s, original]
        end
      end

      io.puts "Rebuilt #{rules.count} rules. Booked sessions at the old time (kept, closed to new bookings): #{booked.size}"
      booked.each do |s, original|
        io.puts "#{s.id} #{s.provider.name} #{s.starts_at.in_time_zone(zone).strftime('%a %d %b %H:%M')} " \
                "#{s.kind} #{s.booked_count}/#{original} booked — closed to new bookings"
      end

      { rules: rules.count, booked: booked.size }
    end
  end
end
