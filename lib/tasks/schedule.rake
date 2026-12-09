namespace :schedule do
  desc "Rebuild future open weekly-session slots in Cairo time (booked sessions are kept)"
  task rebuild_future_slots: :environment do
    ProviderApp::ScheduleRebuild.call(io: $stdout)
  end
end
