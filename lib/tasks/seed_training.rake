namespace :seed do
  desc "Add demo academies and private coaches (approved, bookable). Safe to re-run; not for production."
  task training_demo: :environment do
    require Rails.root.join("db/seeds/training_demo").to_s
    TrainingDemoSeed.run(io: $stdout)
  end
end
