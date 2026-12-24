ENV["RAILS_ENV"] ||= "test"
ENV["JWT_ACCESS_SECRET"] = "test-access-secret"
ENV["STORAGE_DRIVER"] = "local"
ENV["LOCAL_STORAGE_DIR"] = "tmp/test-storage"
# Tests never reach a real SMS or WhatsApp provider, whatever the shell says: codes go to the log, and a test that needs
# another driver sets it (with its HTTP stubbed) and puts it back. The same for the WhatsApp messages (WHATSAPP_DRIVER).
ENV["SMS_DRIVER"] = "console"
ENV.delete("WHATSAPP_DRIVER")
# Codes are queued sealed under the shared TEST key (the same as coaches_api src/otp/code-seal.fixture.json). The dev
# fallback tests take it away for their block (QueuedCodes#without_code_queue_key).
require "json"
ENV["CODE_QUEUE_KEY"] = JSON.parse(File.read(File.expand_path("fixtures/files/code_seal.json", __dir__)))["key"]
require_relative "../config/environment"

# Before rails/test_help, which can reload the schema. A DATABASE_URL in the shell overrides
# database.yml, so this stops a test run from resetting the database shared with the Node API.
SharedDbGuard.assert_safe!(ActiveRecord::Base.connection_db_config.database)

require "rails/test_help"

# Most tests are about coaches clients can already book, so a member made here directly is approved. What CoachNa has not
# decided yet is made through ProviderApp::AcademyCoaches, or says "waiting" itself (coach_approval_test.rb).
GymUser.attribute :approval_status, :string, default: "approved"
# A seeded sport's fixed id, md5('coachna-sport:' || key)::uuid (Node migration 0116), without a query.
module TestSportIds
  def self.of(key)
    hex = ::Digest::MD5.hexdigest("coachna-sport:#{key}")
    [ hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12] ].join("-")
  end
end

# The two documents every database starts with (Node migration 0111).
swimming_id = TestSportIds.of("swimming")
[ [ "Lifeguard card", "بطاقة المنقذ" ], [ "Swim instructor card", "بطاقة مدرب السباحة" ] ].each_with_index do |(en, ar), i|
  SportDocument.active.find_by(sport_id: swimming_id, name_en: en) ||
    SportDocument.create!(sport_id: swimming_id, name_en: en, name_ar: ar, from_academy_coach: true, show_to_clients: true, created_at: Time.utc(2026, 1, 1) + i)
end
# An approved academy coach has every document of the sports they start with. Sports are given after the coach is saved
# (`sport_ids=`, coach_sports), so the documents are added the first time a member gets sports. A sport added later waits
# for its documents, as in the app.
GymUser.prepend(Module.new do
  def sport_ids=(ids)
    first = !coach_sports.exists?
    super
    return unless first && provider.kind == "academy" && approval_status == "approved"

    sent = sport_document_files.pluck(:sport_document_id)
    added = SportDocument.active.where(from_academy_coach: true, sport_id: ids).where.not(id: sent).map do |document|
      sport_document_files.create!(sport_document: document, provider: provider, file_key: "test/#{document.id}.jpg", file_mime: "image/jpeg", status: "approved")
    end
    return if added.empty?

    # A3: the academy's set is read from its saved mark (provider_sports.documents_approved). The app never lets a coach teach a
    # sport outside the academy's list, so the sport is added to it, and the mark is refreshed.
    sports = added.map { _1.sport_document.sport_id }.uniq
    ProviderSport.insert_all(sports.map { { provider_id: provider_id, sport_id: _1, created_at: Time.current } }, unique_by: %i[provider_id sport_id])
    ActiveRecord::Base.transaction { ProviderApp::DocumentsMark.refresh!(provider_id: provider_id, sport_ids: sports) }
  end
end)

module ActiveSupport
  class TestCase
    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...

    # A seeded sport's fixed id, md5('coachna-sport:' || key)::uuid, without a query.
    def sport_id(key) = TestSportIds.of(key)

    # Gives a provider (provider_sports) or an academy member (coach_sports) exactly these sports, by key; returns it.
    # The record must be saved first.
    def give_sports(member_or_provider, *keys)
      member_or_provider.sport_ids = keys.flatten.map { |key| sport_id(key.to_s) }
      member_or_provider
    end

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
