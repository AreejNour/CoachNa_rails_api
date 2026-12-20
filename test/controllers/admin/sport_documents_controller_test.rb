require "test_helper"
require "support/sport_documents"
require "support/trips"

class Admin::SportDocumentsControllerTest < ActionDispatch::IntegrationTest
  include SportDocuments
  include Trips

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def add(sport: "football", name_en: "First aid", name_ar: "إسعافات أولية", from: %w[academy_coach], **more)
    post "/admin/sport-documents", params: { sport_document: { sport: sport, name_en: name_en, name_ar: name_ar, from: from, **more } }
  end

  def academy(n, status: "approved", sports: %w[football], coaches: 1, **attrs)
    place = Provider.create!(kind: "academy", name: "A#{n}", status: status, **attrs)
    owner = place.gym_users.create!(name: "Owner #{n}", phone: "+2014#{n.to_s.rjust(8, "0")}", status: "active", is_owner: true, coaches: false, email: "o#{n}@example.com")
    coaches.times { |i| place.gym_users.create!(name: "C", phone: "+2015#{(n * 10 + i).to_s.rjust(8, "0")}", status: "active", coaches: true, sports: sports, approval_status: "waiting") }
    owner
  end

  def football = SportDocument.active.where(sport: "football").order(:created_at)

  test "nothing without signing in" do
    delete "/admin/logout"
    get "/admin/sport-documents"
    assert_redirected_to "/admin/login"
    add
    assert_empty football
  end

  test "every sport is on the page, with its documents; the menu leads there" do
    get "/admin/sport-documents"
    assert_response :success
    assert_select ".card", ProviderApp::Sports::KEYS.size
    assert_select "#swimming .name", 2
    assert_select "#football", /No documents needed/
    assert_select "a[href='/admin/sport-documents']", /Sport documents/
    get "/admin/sport-documents/new", params: { sport: "tennis" }
    assert_select "h1", /Tennis/
  end

  test "both names and a sender are required, up to 60 characters, and what was typed stays" do
    { { name_en: " " } => /English and in Arabic/, { name_ar: "" } => /English and in Arabic/, { name_en: "x" * 61 } => /60 characters/, { from: [] } => /who sends it/,
      { sport: "chess" } => /sport/ }.each do |wrong, message|
      add(**wrong)
      assert_response :unprocessable_entity, wrong.inspect
      assert_select ".flash.alert", message
    end
    assert_empty football
    add(name_ar: "")
    assert_select "input[name='sport_document[name_en]'][value='First aid']"
    add(name_en: "x" * 60)
    assert_equal 1, football.count
  end

  test "a name is used once in a sport, whatever the case or spaces, and is free again once removed" do
    add
    add(name_en: "  FIRST   aid ", name_ar: "اسم آخر")
    assert_select ".flash.alert", /already has a document with this name/
    add(name_en: "Other", name_ar: " إسعافات أولية")
    assert_response :unprocessable_entity
    add(sport: "tennis")
    assert_redirected_to "/admin/sport-documents"
    delete "/admin/sport-documents/#{football.first.id}"
    assert_empty football
    add
    assert_equal 1, football.count
    assert_equal 2, SportDocument.where(sport: "football").count
  end

  test "a second click that got past the check adds nothing" do
    input = Admin::SportDocumentInputValidator.call!({ name_en: "First aid", name_ar: "إسعافات", from: %w[academy_coach] }, sport: "football")
    swap_method(Admin::SportDocumentsContext, :documents, -> { [] }) do
      Admin::AddSportDocumentOrchestrator.call(input)
      assert_raises(Admin::SportDocumentWriter::Taken) { ActiveRecord::Base.transaction(requires_new: true) { Admin::AddSportDocumentOrchestrator.call(input) } }
    end
    assert_equal 1, football.count
  end

  test "editing changes the names only; the sport and who sees it stay; nobody is told" do
    academy(1)
    document = sport_document("First aid")
    patch "/admin/sport-documents/#{document.id}", params: { sport_document: { sport: "tennis", name_en: "First aid card", name_ar: "بطاقة", from: %w[academy_coach], show_to_clients: "1" } }
    assert_equal [ "football", "First aid card", "بطاقة", false ], document.reload.then { [ _1.sport, _1.name_en, _1.name_ar, _1.show_to_clients ] }
    assert_equal 0, OutboxMessage.count
    patch "/admin/sport-documents/#{document.id}", params: { sport_document: { name_en: "First aid card", name_ar: "بطاقة", from: %w[academy_coach] } }
    assert_redirected_to "/admin/sport-documents"
  end

  test "a removed document keeps its files, and can't be edited or removed again" do
    document = sport_document("First aid")
    coach = GymUser.find_by(provider_id: academy(1).provider_id, is_owner: false)
    sport_file(coach, document)
    delete "/admin/sport-documents/#{document.id}"
    assert_equal 1, SportDocumentFile.where(sport_document: document).count
    assert_empty documents_of(coach).entries
    delete "/admin/sport-documents/#{document.id}"
    assert_match(/removed already/, flash[:alert])
    get "/admin/sport-documents/#{document.id}/edit"
    assert_redirected_to "/admin/sport-documents"
  end

  test "a new document is told once to each owner with a coach of the sport, in the app, and opens the team" do
    told = [ academy(1, coaches: 3), academy(2, status: "incomplete"), academy(3, status: "pending_review"), academy(4, sports: %w[football tennis]) ]
    one_sport = academy(5, sports: %w[football])
    one_sport.provider.update!(sports: %w[tennis]) # the academy's one sport wins
    academy(6, status: "suspended")
    academy(7, sports: %w[tennis])
    academy(8, coaches: 0)
    Provider.create!(kind: "trainer", name: "T", status: "approved", sports: %w[football]).gym_users.create!(name: "T", phone: "+201600000000", status: "active", is_owner: true, coaches: true, sports: %w[football])
    add
    assert_equal told.map(&:id).sort, Notification.where(type: "coach_status").pluck(:recipient_id).sort
    push = OutboxMessage.where(kind: "push").first.payload
    assert_equal [ "Football needs a new document", "مستند جديد مطلوب في كرة القدم", "provider_coaches" ], [ push["title"]["en"], push["title"]["ar"], push["data"]["screen"] ]
    assert_match(/\AFirst aid\./, push["body"]["en"])
    assert_equal 0, OutboxMessage.where(kind: "email").count
  end

  test "as many trips for one owner as for sixty" do
    input = ->(name) { Admin::SportDocumentInputValidator.call!({ name_en: name, name_ar: name, from: %w[academy_coach] }, sport: "football") }
    academy(1)
    one = trips { Admin::AddSportDocumentOrchestrator.call(input.("One")) }.size
    (2..60).each { academy(_1) }
    assert_equal one, trips { Admin::AddSportDocumentOrchestrator.call(input.("Two")) }.size
    assert_equal 61, OutboxMessage.where(kind: "push").count
  end
end
