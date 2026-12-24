require "test_helper"

# A2: a coach without app access is told through the owner only where Node's notification service loads the recipient.
# So Rails never writes a push or a notification row for a `provider` itself: every notice to staff is a `Notify` request.
class ProviderApp::ProviderRecipientsGuardTest < ActiveSupport::TestCase
  DIRECT = /recipient: \{ type: "provider"|recipient_type: "provider"/
  # Reads only: the staff member's own list.
  ALLOWED = %w[app/services/provider_app/notifications.rb].freeze

  test "no notice to staff leaves outside Notify" do
    direct = Dir[Rails.root.join("app/**/*.rb")].select { File.read(_1).match?(DIRECT) }
                                                .map { Pathname(_1).relative_path_from(Rails.root).to_s }
    assert_equal ALLOWED, direct.sort
  end
end
