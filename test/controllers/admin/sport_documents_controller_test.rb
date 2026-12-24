require "test_helper"
require "support/documents_mark"
require "support/sport_documents"
require "support/trips"

class Admin::SportDocumentsControllerTest < ActionDispatch::IntegrationTest
  include SportDocuments
  include Trips

  include DocumentsMark

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def add(sport: "football", name_en: "First aid", name_ar: "إسعافات أولية", from: %w[academy_coach], **more)
    post "/admin/sport-documents", params: { sport_document: { sport: sport, name_en: name_en, name_ar: name_ar, from: from, **more } }
  end

  # `sports`: the academy's own list (provider_sports). `coach_sports`: what each of its coaches teaches.
  def academy(n, status: "approved", sports: %w[football], coach_sports: sports, coaches: 1, **attrs)
    place = Provider.create!(kind: "academy", name: "A#{n}", status: status, **attrs)
    place.sport_ids = sports.map { sport_id(_1) }
    owner = place.gym_users.create!(name: "Owner #{n}", phone: "+2014#{n.to_s.rjust(8, "0")}", status: "active", is_owner: true, coaches: false, email: "o#{n}@example.com")
    coaches.times do |i|
      coach = place.gym_users.create!(name: "C", phone: "+2015#{(n * 10 + i).to_s.rjust(8, "0")}", status: "active", coaches: true, approval_status: "waiting")
      coach.sport_ids = coach_sports.map { sport_id(_1) }
    end
    owner
  end

  def football = SportDocument.active.where(sport_id: sport_id("football")).order(:created_at)
  def sport(key) = Sport.find_by!(key: key)

  test "nothing without signing in" do
    delete "/admin/logout"
    get "/admin/sport-documents"
    assert_redirected_to "/admin/sports"
    follow_redirect!
    assert_redirected_to "/admin/login"
    add
    assert_empty football
  end

  test "the old Sport documents address leads to the Sports page; the add form still names its sport" do
    get "/admin/sport-documents"
    assert_redirected_to "/admin/sports"
    Sport.where(key: "tennis").update_all(name_en: "Lawn tennis")
    get "/admin/sport-documents/new", params: { sport: "tennis" }
    assert_select "h1", /Lawn tennis/
    assert_select "input[name='sport_document[sport]'][value=tennis]"
    get "/admin/sports"
    assert_select "nav.side a[href='/admin/sports']", /Sports/
    assert_select "nav.side a[href='/admin/sport-documents']", 0
  end

  test "the notice says owners were told only when someone was" do
    add(sport: "padel")
    assert_equal "First aid added to Padel.", flash[:notice]
    academy(1, sports: %w[padel])
    add(sport: "padel", name_en: "Card", name_ar: "بطاقة")
    assert_equal "Card added to Padel. Owners of academies with this sport have been told.", flash[:notice]
  end

  test "the document pages and form have icons" do
    get "/admin/sport-documents/new?sport=padel"
    assert_select "h1 svg use"
    assert_select "form label svg use", minimum: 4
  end

  test "adding a document to padel stores padel's id" do
    add(sport: "padel")
    assert_redirected_to "/admin/sports/padel"
    assert_equal "First aid added to Padel.", flash[:notice]
    document = SportDocument.active.find_by!(name_en: "First aid")
    assert_equal [ sport_id("padel"), "padel" ], [ document.sport_id, document.sport_key ]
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
    assert_redirected_to "/admin/sports/tennis"
    delete "/admin/sport-documents/#{football.first.id}"
    assert_empty football
    add
    assert_equal 1, football.count
    assert_equal 2, SportDocument.where(sport_id: sport_id("football")).count
  end

  test "a second click that got past the check adds nothing" do
    input = Admin::SportDocumentInputValidator.call!({ name_en: "First aid", name_ar: "إسعافات", from: %w[academy_coach] }, sport: sport("football"))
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
    assert_equal [ "football", "First aid card", "بطاقة", false ], document.reload.then { [ _1.sport_key, _1.name_en, _1.name_ar, _1.show_to_clients ] }
    assert_equal 0, OutboxMessage.count
    patch "/admin/sport-documents/#{document.id}", params: { sport_document: { name_en: "First aid card", name_ar: "بطاقة", from: %w[academy_coach] } }
    assert_redirected_to "/admin/sports/football"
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
    assert_redirected_to "/admin/sports"
  end

  test "a new document is told once to each owner of an academy with the sport in its list, in the app, and opens the team" do
    told = [ academy(1, coaches: 3), academy(2, status: "incomplete"), academy(3, status: "pending_review"), academy(4, sports: %w[football tennis]),
             academy(5, coaches: 0), academy(6, sports: %w[football tennis], coach_sports: %w[tennis]) ] # the academy's list counts
    academy(7, status: "suspended")
    academy(8, sports: %w[tennis])
    academy(9, sports: %w[tennis], coach_sports: %w[football]) # a coach's sport outside the list doesn't
    trainer = Provider.create!(kind: "trainer", name: "T", status: "approved")
    trainer.sport_ids = [ sport_id("football") ]
    trainer.gym_users.create!(name: "T", phone: "+201600000000", status: "active", is_owner: true, coaches: true)
    add
    # One notice each (Notify; the words, naming the sport and the document, are Node's: src/notify/catalog/places.ts).
    requests = OutboxMessage.where(kind: "notify").where("payload->>'type' = 'sport_document.added'").map(&:payload)
    assert_equal told.map(&:id).sort, requests.map { _1.dig("to", "id") }.sort
    document = SportDocument.find_by!(name_en: "First aid")
    assert_equal [ [ "sport_document.added", %w[in_app push], { "sportDocumentId" => document.id }, {} ] ],
                 requests.map { _1.values_at("type", "channels", "refs", "facts") }.uniq
    assert_equal 0, OutboxMessage.where(kind: %w[push email]).count
  end

  test "as many trips for one owner as for sixty" do
    input = ->(name) { Admin::SportDocumentInputValidator.call!({ name_en: name, name_ar: name, from: %w[academy_coach] }, sport: sport("football")) }
    academy(1)
    one = trips { Admin::AddSportDocumentOrchestrator.call(input.("One")) }.size
    (2..60).each { academy(_1) }
    assert_equal one, trips { Admin::AddSportDocumentOrchestrator.call(input.("Two")) }.size
    assert_equal 61, OutboxMessage.where(kind: "notify").where("payload->>'type' = 'sport_document.added'").count
  end

  # A3 Task 3, path 12: a per-coach document added or removed by the admin refreshes every academy of the sport.
  def ready_swimming_academy
    place = give_sports(Provider.create!(kind: "academy", name: "Pool", status: "approved"), :swimming)
    holder = place.gym_users.create!(name: "Omar", phone: "+2016#{rand(10_000_000..99_999_999)}", status: "active", coaches: true, approval_status: "waiting")
    give_sports(holder, :swimming)
    swim_set!(holder)
    refresh_mark!(place.id)
    assert swim_mark(place)
    place
  end

  test "new per coach document closes ready academies" do
    place = ready_swimming_academy
    add(sport: "swimming", name_en: "First aid", from: %w[academy_coach])
    assert_not swim_mark(place)
  end

  test "removed document opens them" do
    place = ready_swimming_academy
    add(sport: "swimming", name_en: "First aid", from: %w[academy_coach])
    assert_not swim_mark(place)
    delete "/admin/sport-documents/#{SportDocument.active.find_by!(sport_id: sport_id("swimming"), name_en: "First aid").id}"
    assert swim_mark(place)
  end

  test "the add form is one card of three sections: name, who sends it, who sees it, then the buttons" do
    get "/admin/sport-documents/new?sport=padel"
    assert_equal [ "Name", "Who sends it?", "Who sees it?" ], css_select("form .card .form-sec .form-sec-label h2").map { _1.text.strip }
    assert_select ".form-sec-label p", /As coaches see it in the app/
    assert_select "label .in-ico input[name='sport_document[name_en]']"
    assert_select "label.tick-row input[type=checkbox][name='sport_document[from][]'][value=academy_coach]"
    assert_select "label.tick-row:not(.locked) input[type=checkbox][name='sport_document[show_to_clients]']:not([disabled])"
    assert_select ".form-sec .hint", /Photos only\. This can't be changed later\./
    assert_select "form .card .form-foot button[type=submit]", /Add document/
    assert_select "form .card .form-foot a[href='/admin/sports/padel']", /Cancel/
  end

  test "on edit, who sees it is locked with a lock icon and the button reads Save" do
    document = sport_document("Padel card", sport: "padel", clients: true)
    get "/admin/sport-documents/#{document.id}/edit"
    assert_select "label.tick-row.locked input[name='sport_document[show_to_clients]'][disabled][checked]"
    assert_select "label.tick-row.locked svg use[href='#i-lock']"
    assert_select ".form-sec .hint", /This can't be changed\. Remove the document and add a new one\./
    assert_select "form .card .form-foot button[type=submit]", /Save/
  end
end
