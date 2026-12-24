require "test_helper"
require "support/sport_documents"
require "support/trips"

class ProviderApp::CoachDocumentsContextTest < ActiveSupport::TestCase
  include SportDocuments
  include Trips

  setup do
    @academy = Provider.create!(kind: "academy", name: "Blue Wave", status: "approved")
    @card = swimming
  end

  def coach(n, **attrs) = @academy.gym_users.create!(name: "C#{n}", phone: "+2011#{n.to_s.rjust(8, "0")}", status: "active", coaches: true, approval_status: "waiting", **attrs).tap { _1.sport_ids = [ sport_id("swimming") ] }
  def load(coaches) = ProviderApp::CoachDocumentsContext.load(coaches: coaches)

  test "three trips for one coach and for a hundred" do
    team = Array.new(100) { coach(_1) }
    team.each { sport_file(_1, @card) }
    assert_equal 3, trips { assert_equal 1, load(team.first(1)).files.size }.size
    assert_equal 3, trips { assert_equal 100, load(team).files.size }.size
  end

  test "each coach's own sports, and each document with its sport, without another trip" do
    mine, other = coach(1), coach(2)
    other.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    loaded = load([ mine, other ])
    assert_equal({ mine.id => [ sport_id("swimming") ], other.id => [ sport_id("swimming"), sport_id("padel") ].sort }, loaded.taught.transform_values(&:sort))
    assert_equal [ "swimming", "Swimming" ], assert_no_trips { [ loaded.documents.first.sport_key, loaded.documents.first.sport.name_en ] }
  end

  test "only the files of the coaches asked about, with their version; no document that was removed or that others send" do
    mine, other = coach(1), coach(2)
    file = sport_file(mine, @card)
    sport_file(other, @card)
    sport_document("Old", archived_at: Time.current)
    SportDocument.create!(sport_id: sport_id("football"), name_en: "Academy licence", name_ar: "رخصة", from_academy: true)
    loaded = load([ mine ])
    assert_equal [ "Lifeguard card", "Swim instructor card" ], loaded.documents.map(&:name_en)
    assert_equal [ file.id ], loaded.files.map(&:id)
    assert_match(/\A\d+\z/, loaded.files.first[:row_version])
  end

  test "nobody: no files, and no error" do
    assert_empty load([]).files
  end

  test "never reads every file, however many others sent" do
    now = Time.current
    ids = Array.new(3000) { SecureRandom.uuid }
    GymUser.insert_all!(ids.map.with_index { |id, i| { id: id, provider_id: @academy.id, name: "Big", phone: "+2012#{i.to_s.rjust(8, "0")}", status: "active", created_at: now, updated_at: now } })
    SportDocumentFile.insert_all!(ids.map { { sport_document_id: @card.id, provider_id: @academy.id, gym_user_id: _1, file_key: "x", file_mime: "image/png", created_at: now, updated_at: now } })
    CoachSport.insert_all!(ids.map { { gym_user_id: _1, sport_id: sport_id("swimming"), created_at: now } })
    ActiveRecord::Base.connection.execute("ANALYZE sport_document_files; ANALYZE gym_users; ANALYZE coach_sports")
    # sport_documents and sports are tiny and read whole; so is provider_sports here (A3: only this academy's rows, a page). Read
    # by its key on large data, inside the functions too: test/models/documents_mark_scans_test.rb.
    assert_equal [], full_scans { load(GymUser.where(id: ids.first(5)).to_a) } - %w[sport_documents sports provider_sports]
  end
end
