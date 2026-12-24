require "test_helper"
require "support/sport_documents"
require "support/trips"

# A3 review I2: no whole read in A3's statements, also inside the SQL functions (full_scans only EXPLAINs the outer statement).
# auto_explain with log_nested_statements reports every statement the functions run, with its plan, as notices.
class DocumentsMarkScansTest < ActiveSupport::TestCase
  include SportDocuments
  include Trips

  # Every table read whole by the block's statements, nested ones included.
  def inner_full_scans
    connection = ActiveRecord::Base.lease_connection
    raw = connection.raw_connection
    notices = []
    raw.set_notice_processor { |message| notices << message }
    connection.execute("LOAD 'auto_explain'")
    connection.execute("SET auto_explain.log_min_duration = 0; SET auto_explain.log_nested_statements = on; SET auto_explain.log_level = notice; SET client_min_messages = notice")
    yield
    File.write(ENV["A3_NOTICES"], notices.join("\n====\n") + "\n######\n", mode: "a") if ENV["A3_NOTICES"]
    notices.flat_map { _1.scan(/Seq Scan on (\w+)/).flatten }.uniq.grep_v(/\Apg_/) # Rails reading its own catalog (types), not ours
  ensure
    connection.execute("SET auto_explain.log_min_duration = -1; SET client_min_messages = warning")
    raw.set_notice_processor { nil }
  end

  setup do
    now = Time.current
    swim = sport_id("swimming")
    @academy = give_sports(Provider.create!(kind: "academy", name: "Crowd", status: "approved"), :swimming)
    # The crowd: 2,000 other academies (3,000 coaches) and 50 coaches here; swimming coaches have a swimming card.
    places = Array.new(2000) { SecureRandom.uuid }
    Provider.insert_all!(places.map.with_index { |id, i| { id: id, kind: "academy", name: "P#{i}", status: "approved", created_at: now, updated_at: now } })
    # Each other academy offers one of five sports, as in real data (a sport is a fraction of all academies).
    sports = %w[swimming padel tennis football basketball].map { sport_id(_1) }
    sport_of = places.each_with_index.to_h { |id, i| [ id, sports[i % 5] ] }.merge(@academy.id => swim)
    ProviderSport.insert_all!(places.map { { provider_id: _1, sport_id: sport_of[_1], created_at: now } })
    here = Array.new(50) { SecureRandom.uuid } # an academy has tens of coaches (the big test academy of Task 0: 50)
    there = Array.new(3000) { SecureRandom.uuid }
    place_of = here.to_h { [ _1, @academy.id ] }.merge(there.each_with_index.to_h { |id, i| [ id, places[i % places.size] ] })
    GymUser.insert_all!(place_of.keys.each_with_index.map { |id, i| { id: id, provider_id: place_of[id], name: "C", phone: "+2013#{i.to_s.rjust(8, "0")}", status: "active", coaches: true, approval_status: "waiting", created_at: now, updated_at: now } })
    CoachSport.insert_all!(place_of.keys.map { { gym_user_id: _1, sport_id: sport_of[place_of[_1]], created_at: now } })
    swimmers = place_of.keys.select { sport_of[place_of[_1]] == swim }
    SportDocumentFile.insert_all!(swimmers.map { { sport_document_id: swimming.id, provider_id: place_of[_1], gym_user_id: _1, file_key: "x", file_mime: "image/png", status: "approved", created_at: now, updated_at: now } })
    ActiveRecord::Base.lease_connection.execute("ANALYZE providers; ANALYZE provider_sports; ANALYZE gym_users; ANALYZE coach_sports; ANALYZE sport_document_files")
    @coach = GymUser.find(here.first)
  end

  def tiny = %w[sport_documents sports] # 2 and 11 rows: one page, read whole whatever the indexes

  test "the refreshes, the booking rule, the holder and the owner's sets read nothing whole" do
    {
      refresh: -> { ActiveRecord::Base.transaction { ProviderApp::DocumentsMark.refresh!(provider_id: @academy.id) } },
      takes: -> { ActiveRecord::Base.lease_connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT coach_takes_clients(?, ?, ?)", @academy.id, @coach.id, sport_id("swimming") ])) },
      documents: -> { ProviderApp::CoachDocumentsContext.load(coaches: [ @coach ]) },
      submit_gap: -> { ProviderApp::ReviewStatus.missing_sport_documents(@academy) },
      owner_sets: -> { ProviderApp::OwnerDocumentSetContext.missing_sports(provider_id: @academy.id) }
    }.each do |name, run|
      assert_equal [], inner_full_scans(&run) - tiny, "#{name} reads a table whole"
    end
  end

  # Review I3: one sport's refresh reads that sport's rows of provider_sports (a fifth of them here). Postgres reads the small table
  # whole instead (its choice); with seq scans off it uses provider_sports_sport_idx and providers_pkey: nothing is missing.
  test "one sport's refresh can read by index" do
    ActiveRecord::Base.lease_connection.execute("SET enable_seqscan = off")
    scans = inner_full_scans { ActiveRecord::Base.transaction { ProviderApp::DocumentsMark.refresh_sport!(sport_id: sport_id("swimming")) } }
    assert_equal [], scans - tiny
  ensure
    ActiveRecord::Base.lease_connection.execute("SET enable_seqscan = on")
  end
end
