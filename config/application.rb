require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
# require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
# require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module CoachNaRailsApi
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks middleware])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true

    require_relative "../lib/middleware/bad_request_envelope"
    config.middleware.use BadRequestEnvelope
    require_relative "../lib/middleware/token_redacting_logger"
    config.middleware.swap Rails::Rack::Logger, TokenRedactingLogger

    # The admin panel (module `admin`) is a server-rendered browser app, so add back the
    # cookies/session/flash middleware the api_only stack drops. The mobile coach API stays
    # token-authed and writes no session.
    config.middleware.use ActionDispatch::Cookies
    config.middleware.use ActionDispatch::Session::CookieStore, key: "_coachna_admin_session"
    config.middleware.use ActionDispatch::Flash
    # Browsers can only POST: the admin's edit and delete forms send PATCH / DELETE as a hidden
    # `_method` field, which api_only drops support for. Only for /admin, so the mobile APIs keep
    # their own body handling and error envelope.
    require_relative "../lib/middleware/admin_method_override"
    config.middleware.use AdminMethodOverride

    # The tables are shared with the Node API, and structure.sql keeps Postgres enums and defaults exactly.
    config.active_record.schema_format = :sql
    # Rails must not rewrite db/structure.sql itself; bin/dump-shared-schema is the only writer.
    config.active_record.dump_schema_after_migration = false

    # CoachNa's commission for a coach with none of their own. Same env var and default as the Node
    # API (CoachNa_api/src/config.ts), which stamps it onto subscriptions at purchase.
    config.x.platform_commission_percent = BigDecimal(ENV.fetch("PLATFORM_COMMISSION_PERCENT", "15"))
  end
end
