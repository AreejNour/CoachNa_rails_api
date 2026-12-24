source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4", ">= 8.1.4.1"
# CSV left Ruby's default gems in 3.4; the admin Money page downloads a CSV.
gem "csv"
# Use postgresql as the database for Active Record
gem "pg", "~> 1.1"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
# gem "jbuilder"

# Password hashing, compatible with the hashes bcryptjs wrote in the Node API
gem "bcrypt", "~> 3.1.22"

# Access tokens, signed the same way as the Node API
gem "jwt", "~> 3.3"

# Phone number parsing and validation
gem "phonelib", "~> 0.11.0"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Document storage on S3-compatible services, the same buckets as the Node API
gem "aws-sdk-s3", "~> 1.0", require: false

# Cross-origin requests, open like the Node API (auth uses Bearer tokens, not cookies)
gem "rack-cors"

# Loads .env in development only. Never in test: a DATABASE_URL there would point tests at the shared database.
gem "dotenv-rails", groups: [ :development ]

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
end

gem "anthropic", "~> 2.10"

gem "bunny", "~> 2.23"
gem "rubyzip", "~> 2.4", require: "zip"
