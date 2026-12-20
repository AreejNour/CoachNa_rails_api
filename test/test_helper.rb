ENV["RAILS_ENV"] ||= "test"
ENV["JWT_ACCESS_SECRET"] = "test-access-secret"
ENV["STORAGE_DRIVER"] = "local"
ENV["LOCAL_STORAGE_DIR"] = "tmp/test-storage"
require_relative "../config/environment"

# Before rails/test_help, which can reload the schema. A DATABASE_URL in the shell overrides
# database.yml, so this stops a test run from resetting the database shared with the Node API.
SharedDbGuard.assert_safe!(ActiveRecord::Base.connection_db_config.database)

require "rails/test_help"

# Most tests are about coaches clients can already book, so a member made here directly is approved. What CoachNa has not
# decided yet is made through ProviderApp::AcademyCoaches, or says "waiting" itself (coach_approval_test.rb).
GymUser.attribute :approval_status, :string, default: "approved"
# An approved swimming coach has both cards.
GymUser.after_create do
  if provider.kind == "academy" && approval_status == "approved"
    ProviderApp::CoachApproval.needed_kinds(self).each { |kind| coach_cards.create!(kind: kind, image_key: "test/#{kind}.jpg", image_mime: "image/jpeg", status: "approved") }
  end
end

module ActiveSupport
  class TestCase
    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...

    # Every feature on, so a test is about its own subject; the feature tests switch off what they need.
    setup { switch_features }

    # Everything on but these.
    def switch_features(off: [])
      now = Time.current
      AppFeature.upsert_all(AppFeature::KEYS.map { |key| { key: key, enabled: off.exclude?(key), created_at: now, updated_at: now } })
    end

    # Minitest 6 has no Object#stub; swap the singleton method for the block's duration.
    def swap_method(target, name, impl)
      original = target.method(name)
      target.define_singleton_method(name) { |*args, **kwargs| impl.call(*args, **kwargs) }
      yield
    ensure
      target.define_singleton_method(name, original)
    end
  end
end
