module ProviderApp
  # One-off repair: regenerate every published rule's future open slots in Cairo time.
  # Booked future sessions are left exactly as they were and listed in the output.
  module ScheduleRebuild
    def self.call(io: $stdout)
      zone   = ProviderApp::ScheduleTime::ZONE
      rules  = AvailabilityRule.where(published: true).includes(:provider)
      booked = []

      rules.find_each do |rule|
        ActiveRecord::Base.transaction do
          ProviderApp::SlotGenerator.purge_future_open(rule)
          ProviderApp::SlotGenerator.materialize_rule(rule)
        end
        booked.concat(rule.session_slots.upcoming.where("booked_count > 0").to_a)
      end

      io.puts "Rebuilt #{rules.count} rules. Booked future sessions kept at their booked time: #{booked.size}"
      booked.each do |s|
        io.puts "#{s.id} #{s.provider.name} #{s.starts_at.in_time_zone(zone).strftime('%a %d %b %H:%M')}"
      end

      { rules: rules.count, booked: booked.size }
    end
  end
end
