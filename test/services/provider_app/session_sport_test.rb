require "test_helper"
require "support/documents_mark"

# Whose sports count (sports table design, rule 1): a private coach's one sport, an academy coach's own sports, and for
# academy packages the sports its coaches teach. The academy's list is only what clients browse by.
class ProviderApp::SessionSportServiceTest < ActiveSupport::TestCase
  def sport(key) = Sport.find_by!(key: key).id

  include DocumentsMark

  setup do
    @academy = Provider.create!(name: "Acad", kind: "academy", status: "approved")
    @academy.sport_ids = [ sport("swimming"), sport("padel") ]
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201088770001", is_owner: true, status: "active")
    @ahmed = GymUser.create!(provider: @academy, name: "Ahmed", phone: "+201088770002", status: "active", coaches: true)
    @ahmed.sport_ids = [ sport("swimming") ]
  end

  test "an academy coach's choices are their own sports, not the academy's list" do
    assert_equal [ sport("swimming") ], ProviderApp::SessionSport.choices(@academy, @ahmed.id)
  end

  # A4: no coach at an academy is nobody yet (the academy will choose); the owner's own carry the owner's id.
  test "no coach given at an academy means what anyone coaching here teaches; the owner's id their own sports" do
    assert_equal [ sport("swimming") ], ProviderApp::SessionSport.choices(@academy, nil)
    assert_equal [], ProviderApp::SessionSport.choices(@academy, @owner.id)
    @owner.sport_ids = [ sport("padel") ]
    assert_equal [ sport("padel") ], ProviderApp::SessionSport.choices(@academy, @owner.id)
  end

  test "academy packages can only be sports its coaches teach" do
    assert_equal [ sport("swimming") ], ProviderApp::SessionSport.package_choices(@academy)
  end

  test "a private coach's choices are their one sport" do
    trainer = Provider.create!(name: "Omar", kind: "trainer", status: "approved")
    trainer.sport_ids = [ sport("tennis") ]

    assert_equal [ sport("tennis") ], ProviderApp::SessionSport.choices(trainer, nil)
    assert_equal [ sport("tennis") ], ProviderApp::SessionSport.package_choices(trainer)
  end

  test "within_list! refuses a coach sport the academy's list lacks; the list is unchanged" do
    error = assert_raises(ApiError) do
      ProviderApp::SessionSport.changing!(@academy) { ProviderApp::SessionSport.within_list!(@academy, [ sport("swimming"), sport("football") ]) }
    end

    assert_equal [ 400, "sport not in academy" ], [ error.status, error.message ]
    assert_equal %w[swimming padel], @academy.reload.sport_keys
    assert_nothing_raised { ProviderApp::SessionSport.within_list!(@academy, [ sport("padel") ]) }
  end

  # The test helper approves the documents of a member's first sports only: a sport added later waits for its documents.
  test "test helper: a sport added later to an approved coach gets no approved files" do
    padel_card = SportDocument.create!(sport_id: sport("padel"), name_en: "Padel card", name_ar: "بطاقة البادل", from_academy_coach: true)
    swim_cards = SportDocument.active.where(sport_id: sport("swimming"), from_academy_coach: true).ids

    assert_equal swim_cards.sort, @ahmed.sport_document_files.pluck(:sport_document_id).sort
    @ahmed.sport_ids = [ sport("swimming"), sport("padel") ]
    assert_not @ahmed.sport_document_files.exists?(sport_document_id: padel_card.id)
  end

  # Approved 2026-12-22: a place with no upcoming sessions locks nothing else, so its row is locked too, after the sessions.
  test "changing! locks the upcoming sessions, then the place's row FOR NO KEY UPDATE" do
    sql = []
    callback = ->(*, payload) { sql << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      ProviderApp::SessionSport.changing!(@academy) { nil }
    end

    provider_lock = sql.index { _1.match?(/FROM "providers".*FOR NO KEY UPDATE/m) }
    sessions_lock = sql.index { _1.match?(/session_slots.*FOR (NO KEY )?UPDATE/m) }
    assert provider_lock, "no FOR NO KEY UPDATE on providers in:\n#{sql.join("\n")}"
    assert sessions_lock && sessions_lock < provider_lock, "the sessions must be locked before the place"
  end

  test "parse turns a key into its id; nothing sent is nil; an unknown key is a 400" do
    assert_equal sport("padel"), ProviderApp::SessionSport.parse("padel")
    assert_nil ProviderApp::SessionSport.parse("")
    assert_equal 400, assert_raises(ApiError) { ProviderApp::SessionSport.parse("chess") }.status
  end

  # A3 Task 3, path 10: `sport_ids=` deletes and re-inserts every provider_sports row (mark false); the save refreshes after it.
  test "saving sport list keeps approved mark" do
    assert swim_mark(@academy), "Ahmed holds the approved set (test_helper)"
    ProviderApp::SessionSport.save_list!(@academy, [ sport("swimming"), sport("padel") ])
    assert swim_mark(@academy)
    assert takes_clients_sql(@academy.id, @ahmed.id, sport("swimming"))
  end

  test "added sport with holder opens at once" do
    ProviderSport.where(provider_id: @academy.id, sport_id: sport("swimming")).delete_all
    ProviderApp::SessionSport.save_list!(@academy, [ sport("swimming"), sport("padel") ])
    assert swim_mark(@academy)
  end

  # Review M1: saving the same list keeps each row (and its mark) as it is; only removed rows go and added rows come.
  test "sport_ids= keeps the rows of sports still in the list" do
    ProviderSport.where(provider_id: @academy.id).update_all(documents_approved: true)
    @academy.sport_ids = [ sport("swimming"), sport("padel"), sport("tennis") ]
    marks = ProviderSport.where(provider_id: @academy.id).pluck(:sport_id, :documents_approved).to_h
    assert_equal({ sport("swimming") => true, sport("padel") => true, sport("tennis") => false }, marks)
    @academy.sport_ids = [ sport("swimming") ]
    assert_equal [ sport("swimming") ], ProviderSport.where(provider_id: @academy.id).pluck(:sport_id)
  end
end
