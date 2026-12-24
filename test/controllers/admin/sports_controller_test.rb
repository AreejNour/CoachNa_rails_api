require "test_helper"
require "support/sport_documents"
require "support/trips"

class Admin::SportsControllerTest < ActionDispatch::IntegrationTest
  include SportDocuments
  include Trips

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def rows = css_select("tbody tr[data-sport]")

  test "nothing without signing in" do
    delete "/admin/logout"
    get "/admin/sports"
    assert_redirected_to "/admin/login"
  end

  test "lists every sport in position order, Swimming first, with its icon, names and an Open link" do
    get "/admin/sports"
    assert_response :success
    assert_equal Sport.ordered.pluck(:key), rows.map { _1["data-sport"] }
    assert_equal 11, rows.size
    assert_equal "swimming", rows.first["data-sport"]
    assert_select "tr[data-sport=swimming] .name", "Swimming"
    assert_select "tr[data-sport=swimming] [lang=ar]", Sport.find_by!(key: "swimming").name_ar
    assert_select "tr[data-sport=swimming] svg use[href='#i-sport-#{Sport.find_by!(key: "swimming").icon}']"
    assert_select "tr[data-sport=swimming]", /2 documents/
    assert_select "tr[data-sport=swimming] a[href='/admin/sports/swimming']", /Open/
    assert_select "tr[data-sport=swimming]", /No photo/
    assert_select "a[href='/admin/sports/new']", /Add a sport/
    assert_select "a[href='/admin/sports/new'] svg use"
    assert_select "tr[data-sport=swimming] td.order", "1"
    assert_select "tr[data-sport=swimming] details.action-menu summary[aria-label='More for Swimming']"
    assert_select "tr[data-sport=swimming] .action-panel a[href=?]", "/admin/sport-documents/new?sport=swimming", text: /Add a required document/
  end

  test "counts a sport's active documents" do
    sport_document("Padel licence", sport: "padel")
    sport_document("Old one", sport: "padel", archived_at: Time.current)
    get "/admin/sports"
    assert_select "tr[data-sport=padel]", /1 document\b/
    assert_select "tr[data-sport=football]", /No documents/
  end

  test "a hidden sport shows Hidden and a Show button; a shown one Shown and Hide" do
    Sport.where(key: "padel").update_all(shown: false)
    get "/admin/sports"
    assert_select "tr[data-sport=padel] .pill", /Hidden/
    assert_select "tr[data-sport=padel] form[action='/admin/features/sports/padel'] button", /Show/
    assert_select "tr[data-sport=padel] form input[name=enabled][value='1']"
    assert_select "tr[data-sport=swimming] .pill", /Shown/
    assert_select "tr[data-sport=swimming] form[action='/admin/features/sports/swimming'] button", /Hide/
  end

  test "a sport with a photo shows its thumbnail" do
    Sport.where(key: "padel").update_all(photo_key: "sport-photos/x.jpg", photo_mime: "image/jpeg")
    get "/admin/sports"
    assert_select "tr[data-sport=padel] img[src^='/admin/sport-photos/padel/image']"
  end

  test "an unknown icon is drawn as award" do
    Sport.where(key: "padel").update_all(icon: "rocket")
    get "/admin/sports"
    assert_select "tr[data-sport=padel] svg use[href='#i-sport-award']"
  end

  test "the sidebar has Sports, not Sport photos or Sport documents" do
    get "/admin/sports"
    assert_select "nav.side a[href='/admin/sports'][aria-current=page]", /Sports/
    assert_select "nav.side a", text: /Sport photos/, count: 0
    assert_select "nav.side a", text: /Sport documents/, count: 0
  end

  test "the layout draws a symbol for every sport icon" do
    get "/admin/sports"
    Admin::SportIcons::NAMES.each { assert_select "svg symbol#i-sport-#{_1}" }
  end

  test "every sport in the table uses a known icon" do
    Sport.pluck(:icon).each { assert Admin::SportIcons.valid?(_1), "#{_1} is not in the icon list" }
    assert_not Admin::SportIcons.valid?("rocket")
    assert_not Admin::SportIcons.valid?(nil)
  end

  def add_sport(en: "Squash", ar: "الإسكواش", icon: "target", documents: {}, photo: nil)
    post "/admin/sports", params: { sport: { name_en: en, name_ar: ar, icon: icon, documents: documents, photo: photo }.compact }
  end

  test "the add form has the names, the Arabic hint, every icon, an optional photo and no document rows" do
    get "/admin/sports/new"
    assert_response :success
    assert_select "form[action='/admin/sports'][method=post][enctype='multipart/form-data']"
    assert_select "input[name='sport[name_en]'][required]"
    assert_select "input[name='sport[name_ar]'][required][dir=rtl]"
    assert_select "form", /Write the Arabic name with ال, for example السباحة\./
    Admin::SportIcons::NAMES.each do |icon|
      assert_select "input[type=radio][name='sport[icon]'][value='#{icon}'] ~ svg use[href='#i-sport-#{icon}']"
    end
    assert_select "input[type=file][name='sport[photo]']:not([required])"
    assert_select "#document-rows .document-row", count: 0
    assert_select "template#document-template .document-row button.document-remove", /Remove/
    assert_select "button#add-document svg use", count: 1
    assert_select "button#add-document", /Add a document/
    assert_select "input[name='sport[key]']", count: 0
  end

  test "adding a sport saves it hidden and last, and opens it" do
    add_sport(documents: { "0" => { name_en: "Squash licence", name_ar: "رخصة الإسكواش", from: [ "academy_coach" ] } })
    assert_redirected_to "/admin/sports/squash"
    assert_equal "Squash added. It is hidden: show it when coaches are ready.", flash[:notice]
    sport = Sport.find_by!(key: "squash")
    assert_equal [ 12, false ], [ sport.position, sport.shown ]
    assert_equal [ "Squash licence" ], SportDocument.active.where(sport_id: sport.id).pluck(:name_en)
  end

  test "a taken name shows the form again and saves nothing" do
    assert_no_difference -> { Sport.count } do
      add_sport(en: "Padel!", ar: "بادل")
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", "A sport called Padel already exists."
    assert_select "input[name='sport[name_en]'][value='Padel!']"
  end

  test "an Arabic name another sport already has says which sport" do
    add_sport(en: "Squash", ar: "السباحة")
    assert_response :unprocessable_entity
    assert_select ".flash.alert", "Another sport (Swimming) already uses this Arabic name."
  end

  test "an English name that makes a key too long is refused with a clear message" do
    assert_no_difference -> { Sport.count } do
      add_sport(en: "ß" * 40)
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", "Use a shorter English name."
  end

  test "a failed add form with a photo asks for the photo again" do
    assert_no_difference -> { Sport.count } do
      add_sport(en: "Padel!", ar: "بادل", photo: photo)
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", "A sport called Padel already exists. Choose the photo again."
  end

  test "the Sports page title has an icon" do
    get "/admin/sports"
    assert_select "h1 svg use"
  end

  test "an Arabic name without Arabic letters is refused" do
    assert_no_difference -> { Sport.count } do
      add_sport(ar: "Squash")
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /Arabic/
  end

  test "a document row with no Arabic name shows the form again with both rows filled in" do
    rows = { "0" => { name_en: "Card", name_ar: "بطاقة", from: [ "academy_coach" ], show_to_clients: "1" },
             "7" => { name_en: "Licence", name_ar: "", from: [ "academy_coach" ] } }
    assert_no_difference [ -> { Sport.count }, -> { SportDocument.count } ] do
      add_sport(icon: "bike", documents: rows)
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /Arabic/
    assert_select "input[name='sport[name_en]'][value='Squash']"
    assert_select "input[name='sport[name_ar]'][value='الإسكواش']"
    assert_select "input[name='sport[icon]'][value=bike][checked]"
    assert_select "#document-rows .document-row", count: 2
    assert_select "#document-rows input[name='sport[documents][0][name_en]'][value='Card']"
    assert_select "#document-rows input[name='sport[documents][0][name_ar]'][value='بطاقة']"
    assert_select "#document-rows input[name='sport[documents][0][show_to_clients]'][checked]"
    assert_select "#document-rows input[name='sport[documents][7][name_en]'][value='Licence']"
    assert_select "#document-rows input[name='sport[documents][7][from][]'][value=academy_coach][checked]"
    assert_select "#document-rows input[name='sport[documents][7][show_to_clients]']:not([checked])"
  end

  test "a photo on the add form is saved with the sport" do
    add_sport(photo: photo)
    assert_redirected_to "/admin/sports/squash"
    sport = Sport.find_by!(key: "squash")
    assert_match %r{\Asport-photos/}, sport.photo_key
    Admin::BannerImage.delete(sport.photo_key)
  end

  test "a row whose Academy coach box was unticked comes back unticked" do
    rows = { "0" => { name_en: "Card", name_ar: "بطاقة", from: [ "" ] },
             "1" => { name_en: "Licence", name_ar: "رخصة", from: [ "", "academy_coach" ] } }
    add_sport(ar: "Squash", documents: rows)
    assert_response :unprocessable_entity
    assert_select "#document-rows input[name='sport[documents][0][from][]'][value=academy_coach]:not([checked])"
    assert_select "#document-rows input[name='sport[documents][1][from][]'][value=academy_coach][checked]"
    get "/admin/sports/new"
    assert_select "template#document-template input[value=academy_coach][checked]"
  end

  test "a photo that can't be stored leaves the sport added and says to add the photo again" do
    storage = Storage.current
    failing = Object.new
    failing.define_singleton_method(:put) { |*, **| raise IOError, "disk full" }
    failing.define_singleton_method(:delete) { |*| nil }
    Storage.instance_variable_set(:@current, failing)
    begin
      add_sport(photo: photo)
    ensure
      Storage.instance_variable_set(:@current, storage)
    end
    assert_redirected_to "/admin/sports/squash"
    assert_equal "Squash added, but the photo wasn't saved. Add it again.", flash[:alert]
    assert_nil Sport.find_by!(key: "squash").photo_key
  end

  test "a photo too small refuses the form before anything is saved" do
    assert_no_difference -> { Sport.count } do
      add_sport(photo: upload(png(100, 100), type: "image/png", name: "s.png"))
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /600 px/
  end

  test "the page reads sports and documents in 2 queries, whatever the number of documents" do
    # The page's own reads; the sidebar's queue counts (every admin page) are not counted here.
    sports_reads = ->(sent) { sent.grep(/\ASELECT (\S+) FROM "?sport(s|_documents)"?\s/i).size }
    sent = trips { get "/admin/sports" }
    assert_equal 2, sports_reads.(sent)
    %w[padel football tennis].each { |key| 5.times { sport_document("D#{_1}", sport: key) } }
    more = trips { get "/admin/sports" }
    assert_equal 2, sports_reads.(more)
    assert_equal sent.size, more.size
  end

  # A sport's page

  def padel = Sport.find_by!(key: "padel")
  def version = Sport.where(key: "padel").pick(Arel.sql("xmin::text"))
  def edit_padel(en: "Padel tennis", ar: "بادل تنس", icon: "target", version: self.version)
    patch "/admin/sports/padel", params: { sport: { name_en: en, name_ar: ar, icon: icon, version: version } }
  end

  test "a sport's page shows its key as text, the edit form, its photo, documents and Hide/Show, each with an icon" do
    sport_document("Padel licence", sport: "padel")
    get "/admin/sports/padel"
    assert_response :success
    assert_select "h1", /Padel/
    assert_select ".sport-key", /padel/
    assert_select "input[name='sport[key]']", count: 0
    assert_select "form[action='/admin/sports/padel'] input[name=_method][value=patch]"
    assert_select "input[name='sport[name_en]'][value=Padel]"
    assert_select "input[name='sport[name_ar]'][value='#{padel.name_ar}']"
    assert_select "input[name='sport[icon]'][value='#{padel.icon}'][checked]"
    assert_select "input[type=hidden][name='sport[version]'][value='#{version}']"
    assert_select "form[action='/admin/sports/padel'] button[type=submit] svg use"
    assert_select "form[action='/admin/sport-photos/padel'] input[type=file][name='sport_photo[image]']"
    assert_select "form[action='/admin/sport-photos/padel'] button", /Upload/
    assert_select "td", /Padel licence/
    assert_select "a[href=?]", "/admin/sport-documents/new?sport=padel", /Add document/
    assert_select "a[href^='/admin/sport-documents/'][href$='/edit'] svg use"
    assert_select "form[action^='/admin/sport-documents/'] button", /Remove/
    assert_select "form[action='/admin/features/sports/padel'] input[name=return_to][value='/admin/sports/padel']"
    assert_select "form[action='/admin/features/sports/padel'] button svg use"
    assert_select ".btn", minimum: 1
    css_select("main .btn, main button").each { assert_not_empty _1.css("svg use"), "no icon: #{_1.text.squish}" }
  end

  test "renaming Padel to Padel tennis keeps its key, and the client-facing name changes" do
    edit_padel
    assert_redirected_to "/admin/sports/padel"
    assert_equal "Padel tennis saved.", flash[:notice]
    assert_equal [ "padel", "Padel tennis", "بادل تنس", "target" ], padel.attributes.values_at("key", "name_en", "name_ar", "icon")
    get "/admin/sports"
    assert_select "tr[data-sport=padel] .name", "Padel tennis"
  end

  test "the saved notice uses the cleaned name" do
    edit_padel(en: "  Padel   tennis ")
    assert_equal "Padel tennis saved.", flash[:notice]
  end

  test "an edit without a version is refused as bad input and changes nothing" do
    before = padel.attributes
    edit_padel(version: "")
    assert_response :unprocessable_entity
    assert_select ".flash.alert", "Open the sport again and save."
    assert_equal before, padel.attributes
  end

  test "an edit with an old xmin is refused with the alert and changes nothing" do
    read = version
    ActiveRecord::Base.transaction(requires_new: true) { Sport.where(key: "padel").update_all(updated_at: Time.current) }
    before = padel.attributes
    edit_padel(version: read)
    assert_response :conflict
    assert_select ".flash.alert", "Someone changed this sport. Open it again."
    assert_equal before, padel.attributes
    assert_select "input[name='sport[version]'][value='#{version}']"
  end

  test "a bad edit shows the page again with what was typed" do
    edit_padel(en: "Tennis", ar: "Padel")
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /Arabic/
    assert_select "input[name='sport[name_en]'][value=Tennis]"
    assert_select "input[name='sport[icon]'][value=target][checked]"
    assert_equal "Padel", padel.name_en
  end

  test "an unknown sport redirects to the Sports page" do
    get "/admin/sports/chess"
    assert_redirected_to "/admin/sports"
    assert_equal "This sport doesn't exist.", flash[:alert]
    patch "/admin/sports/chess", params: { sport: { name_en: "Chess", name_ar: "الشطرنج", icon: "target", version: "1" } }
    assert_redirected_to "/admin/sports"
    assert_equal "This sport doesn't exist.", flash[:alert]
  end

  test "adding, editing and removing a document from the sport page goes back to /admin/sports/padel" do
    get "/admin/sport-documents/new", params: { sport: "padel" }
    assert_select "a[href='/admin/sports/padel']", /Cancel/
    post "/admin/sport-documents", params: { sport_document: { sport: "padel", name_en: "First aid", name_ar: "إسعافات أولية", from: %w[academy_coach] } }
    assert_redirected_to "/admin/sports/padel"
    document = SportDocument.active.find_by!(name_en: "First aid")
    patch "/admin/sport-documents/#{document.id}", params: { sport_document: { name_en: "First aid card", name_ar: "بطاقة", from: %w[academy_coach] } }
    assert_redirected_to "/admin/sports/padel"
    delete "/admin/sport-documents/#{document.id}"
    assert_redirected_to "/admin/sports/padel"
  end

  test "uploading and removing a photo goes back to the sport page" do
    patch "/admin/sport-photos/padel", params: { sport_photo: { image: photo } }
    assert_redirected_to "/admin/sports/padel"
    get "/admin/sports/padel"
    assert_select "img[src^='/admin/sport-photos/padel/image']"
    assert_select "form[action='/admin/sport-photos/padel'] button", /Replace/
    delete "/admin/sport-photos/padel"
    assert_redirected_to "/admin/sports/padel"
    assert_nil padel.photo_key
  end

  test "hide/show comes back where it started: the sport page, the Sports list, never another address" do
    patch "/admin/features/sports/padel", params: { enabled: "0", return_to: "/admin/sports/padel" }
    assert_redirected_to "/admin/sports/padel"
    assert_not padel.shown
    patch "/admin/features/sports/padel", params: { enabled: "1", return_to: "/admin/sports" }
    assert_redirected_to "/admin/sports"
    %w[https://evil.example/admin/sports //evil.example /admin/sports/padel/../../features /admin/coaches].each do |away|
      patch "/admin/features/sports/padel", params: { enabled: "1", return_to: away }
      assert_redirected_to "/admin/features", away
    end
    get "/admin/sports"
    assert_select "tr[data-sport=padel] form input[name=return_to][value='/admin/sports']"
  end

  test "the list counts the approved places teaching each sport" do
    swim = Sport.find_by!(key: "swimming")
    2.times { |n| ProviderSport.create!(provider: Provider.create!(name: "Swim #{n}", kind: "academy", status: "approved"), sport: swim) }
    ProviderSport.create!(provider: Provider.create!(name: "Waiting swim", kind: "academy", status: "pending_review"), sport: swim)
    get "/admin/sports"
    assert_select "tr[data-sport=swimming] td.providers", /\b#{ProviderSport.joins(:provider).where(sport: swim, providers: { status: "approved" }).count}\b/
    assert_select "tr[data-sport=yoga] td.providers", /None yet|\d/
  end

  test "the list has the shared search and All / Shown / Hidden with their counts" do
    Sport.where(key: "padel").update_all(shown: false)
    get "/admin/sports"
    all = rows.size
    hidden = css_select("tbody tr[data-sport] .pill").count { _1.text.include?("Hidden") }
    assert_select ".lf form.lf-search[action='/admin/sports'] input[type=search][name=q][placeholder=?]", "Search a sport, in English or Arabic"
    assert_select ".lf-panel a.lf-chip.on[href='/admin/sports?filters=open']", text: /\AAll #{all}\z/
    assert_select ".lf-panel a.lf-chip[href='/admin/sports?filters=open&shown=shown']", text: /\AShown #{all - hidden}\z/
    assert_select ".lf-panel a.lf-chip[href='/admin/sports?filters=open&shown=hidden']", text: /\AHidden #{hidden}\z/
    assert_select ".lf-results", "#{all} sports"
  end

  test "Shown and Hidden narrow the rows, the search finds a sport by its English or Arabic name, and the order stays the apps' order" do
    Sport.where(key: "padel").update_all(shown: false)
    get "/admin/sports?shown=hidden"
    assert_includes rows.map { _1["data-sport"] }, "padel"
    assert_not_includes rows.map { _1["data-sport"] }, "swimming"
    assert_select "a.lf-tag", /Hidden/
    get "/admin/sports?shown=shown"
    assert_includes rows.map { _1["data-sport"] }, "swimming"
    assert_not_includes rows.map { _1["data-sport"] }, "padel"
    get "/admin/sports?q=SWIM"
    assert_equal [ "swimming" ], rows.map { _1["data-sport"] }
    assert_select "tr[data-sport=swimming] td.order", "1"
    get "/admin/sports", params: { q: Sport.find_by!(key: "swimming").name_ar }
    assert_equal [ "swimming" ], rows.map { _1["data-sport"] }
    get "/admin/sports?q=padel"
    assert_select "tr[data-sport=padel] td.order", (Sport.order(:position).pluck(:key).index("padel") + 1).to_s
    assert_select "tr[data-sport=padel] form input[name=return_to][value='/admin/sports']"
    get "/admin/sports?q=zzzz"
    assert_select "table", 0
    assert_select "p.empty", "No sports match this view."
  end

  test "each row names the sport as a link, shows For clients before the documents, and the page explains Hide" do
    get "/admin/sports"
    assert_equal [ "Order", "Sport", "For clients", "Required documents", "Providers", "Actions" ], css_select("thead th").map { _1.text.strip }
    assert_select "tr[data-sport=swimming] a.who[href='/admin/sports/swimming'] .name", "Swimming"
    assert_select "tr[data-sport=swimming] a.btn[href='/admin/sports/swimming'] svg use[href='#i-chevron-right']"
    assert_select "p.sports-note svg use[href='#i-alert']"
    assert_select "p.sports-note", /Hiding a sport hides it from clients only\. Coaches can still choose it\./
  end

  test "a sport's page: status next to the title, a photo card with the name on the picture, names and icon as a form section, and documents with icons" do
    sport_document("Padel licence", sport: "padel")
    sport_document("Padel card", sport: "padel", clients: true)
    get "/admin/sports/padel"
    assert_select ".page-head .title-row h1", /Padel/
    assert_select ".page-head .title-row .pill.ok", /Shown to clients/
    assert_select ".sport-hero .sport-hero-pic .sport-tile svg use[href='#i-sport-#{padel.icon}']"
    assert_select ".sport-hero .sport-hero-pic .sport-hero-name", "Padel"
    assert_select ".sport-hero h2 .ico svg use[href='#i-image']"
    assert_select ".sport-hero form[action='/admin/sport-photos/padel'] label.btn input[type=file][name='sport_photo[image]']"
    assert_select ".form-sec .form-sec-label h2", /Names and icon/
    assert_select ".form-sec .form-sec-label p", /The key stays padel whatever the names/
    assert_select "label.icon-pick input[type=radio][name='sport[icon]'][value='#{padel.icon}'][checked]"
    assert_select ".docs-card .card-head h2 .ico svg use[href='#i-doc']"
    assert_select ".docs-card .hint", /What coaches of this sport must send/
    assert_select ".docs-card tbody tr .doc-ico svg use[href='#i-doc']", 2
    assert_select ".docs-card tbody tr .pill", /Clients see it/
    assert_select ".docs-card tbody tr .pill", /Only our team/
  end

  test "a sport with a photo shows it large with its name on it, and Replace" do
    patch "/admin/sport-photos/padel", params: { sport_photo: { image: photo } }
    get "/admin/sports/padel"
    assert_select ".sport-hero .sport-hero-pic img[src^='/admin/sport-photos/padel/image']"
    assert_select ".sport-hero .sport-hero-pic .sport-hero-name", "Padel"
  end

  test "the add form is one card of three sections, a photo drop area, boxed document rows and a bar that says nothing is saved yet" do
    get "/admin/sports/new"
    assert_equal [ "Sport", "Photo", "Required documents" ], css_select("form .card .form-sec .form-sec-label h2").map { _1.text.strip }
    assert_select ".form-sec-label p", /Names clients and coaches see/
    assert_select ".form-sec label.drop input[type=file][name='sport[photo]']"
    assert_select ".form-sec label.drop", /Choose a photo \(optional\)/
    assert_select "template#document-template .document-row.doc-box label.tick-inline input[value=academy_coach]"
    assert_select "template#document-template .document-row .in-ico input[name$='[name_en]']"
    assert_select "button#add-document.btn.soft"
    assert_select "form .save-bar", /Nothing is saved until you press Add sport/
    assert_select "form .save-bar a[href='/admin/sports']", /Cancel/
    assert_select "form .save-bar button[type=submit]", /Add sport/
  end
end
