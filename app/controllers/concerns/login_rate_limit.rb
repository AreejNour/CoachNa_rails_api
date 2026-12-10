# Throttles password login: 10 attempts per 15 minutes, counted separately per IP and per phone.
# The store is looked up on each request (Rails.cache), so it follows the app's configured cache.
module LoginRateLimit
  extend ActiveSupport::Concern

  class LazyStore
    def increment(*args, **options) = Rails.cache.increment(*args, **options)
  end
  STORE = LazyStore.new

  included do
    rate_limit to: 10, within: 15.minutes, only: :login, store: STORE, name: "ip",
               by: -> { request.remote_ip }, with: -> { render_too_many_attempts }
    rate_limit to: 10, within: 15.minutes, only: :login, store: STORE, name: "phone",
               by: -> { login_phone_key }, with: -> { render_too_many_attempts }
  end

  private

  def login_phone_key
    raw = params[:phone].to_s
    country = params[:country]
    normalized = begin
      CoachApp::PhoneNumber.normalize(raw, CoachApp::Input.country(country))
    rescue ApiError
      nil
    end
    normalized || raw.strip
  end

  def render_too_many_attempts
    render_failure(:too_many_requests, "too many attempts")
  end
end
