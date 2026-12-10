require "rack/method_override"

# Rack::MethodOverride for the admin panel's browser forms only (see config/application.rb).
class AdminMethodOverride
  def initialize(app)
    @app = app
    @override = Rack::MethodOverride.new(app)
  end

  def call(env)
    admin = env["PATH_INFO"].to_s.start_with?("/admin")
    admin ? @override.call(env) : @app.call(env)
  end
end
