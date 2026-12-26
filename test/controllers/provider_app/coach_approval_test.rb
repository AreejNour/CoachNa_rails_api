require "test_helper"
require "support/sport_documents"
require "support/trips"

# An academy's coach from being added to being shown to clients: the owner's side, the team's decisions, the messages.
class ProviderApp::CoachApprovalTest < ActionDispatch::IntegrationTest
  include SportDocuments
  include Trips

  setup do
    @provider = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :tennis, :football)
    @branch = @provider.branches.create!(name: "Pool", status: "active", governorate: "cairo", area: "maadi")
    @owner = member("Nour Hassan", is_owner: true, coaches: false, email: "nour-#{SecureRandom.hex(4)}@example.com")
    @coach = member("Sara Fathy", sports: %w[swimming])
    @admin = AdminUser.create!(name: "Team", email: "a#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  end

  def member(name, sports: [], **attrs)
    user = @provider.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", password_hash: "x", **attrs)
    sports.any? ? give_sports(user, *sports) : user
  end

  LIFEGUARD, INSTRUCTOR = "Lifeguard card", "Swim instructor card"
  BOTH = [ LIFEGUARD, INSTRUCTOR ].freeze

  def add_file(name, file = photo, headers: @auth)
    document = name.is_a?(String) ? swimming(name) : name
    post "/provider/coaches/#{@coach.id}/sport-documents/#{document.id}/file", params: { file: file }, headers: headers
  end

  def decide(kind, file, reason: nil)
    version = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
    Admin::DecideSportFileOrchestrator.call(coach: GymUser.find(@coach.id), file_id: file.id, version: version, decision: kind, reason: reason, admin: @admin)
  end

  def team_adds(document, file = photo)
    input = ProviderApp::SportFileInputValidator.call!(file)
    ProviderApp::AddSportFileOrchestrator.call(coach: GymUser.find(@coach.id), document_id: document.id, input: input, by_admin: @admin)
  end

  def approval = response.parsed_body.dig("data", "approval")
  def decision = Admin::CoachApprovalDecision
  def files = SportDocumentFile.where(gym_user_id: @coach.id)
  def waiting = files.find_by!(status: "waiting")
  def file(name) = files.where(sport_document: swimming(name)).order(:created_at).last
  def rule!(coach = @coach) = @provider.availability_rules.create!(branch: @branch, coach: coach, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 8, published: true, sport_id: coach.sport_ids.first)
  def takes? = ProviderApp::SportDocumentService.takes_clients?(@provider, @coach.id, sport_id("swimming"))
  # The owner's notices about Sara (Notify requests; the words are Node's, src/notify/catalog/places.ts, tested there): what
  # happened, and the document or sport it names.
  def notices = OutboxMessage.where(kind: "notify").where("payload->>'type' LIKE 'academy_coach.%'").order(:created_at)
  def pushes = notices.map { told(_1.payload) }
  def emails = notices.select { _1.payload["channels"].include?("email") }.map { _1.payload.dig("to", "id") }

  def told(request)
    assert_equal [ { "type" => "provider", "id" => @owner.id }, @coach.id ], [ request["to"], request.dig("refs", "gymUserId") ]
    document = request.dig("refs", "sportDocumentId")&.then { SportDocument.find(_1) }
    named = request["type"] == "academy_coach.sport_opened" ? document.sport_key : document&.name_en
    [ request["type"].delete_prefix("academy_coach."), named ].compact.join(": ")
  end

  test "a social link must be a user name or a link to that network" do
    patch "/provider/social-links", params: { instagram: "@bluewave", facebook: "", tiktok: "https://www.tiktok.com/@bluewave" }, headers: @auth, as: :json
    assert_response :success
    [ { instagram: "our page is blue wave" }, { facebook: "https://example.com/bluewave" }, { tiktok: "javascript:alert(1)" } ].each do |links|
      patch "/provider/social-links", params: links, headers: @auth, as: :json
      assert_response :bad_request
      assert_equal "invalid social link", response.parsed_body["error"]
    end
    assert_equal "@bluewave", @provider.reload.social_links["instagram"]
  end

  # A3: the academy needs one full set per sport; the coach's own two cards approved are that set, so swimming opens at once,
  # before the team decides on the coach (who isn't rejected). The owner hears "sport opened" once, then "approved".
  test "the coach's two cards approved open swimming before the coach is approved, and the owner hears each once" do
    rule!
    assert_equal [ "package", "coach" ], Admin::ProviderGoLive.missing(@provider)
    get "/provider/coaches", headers: @auth
    sara = response.parsed_body["data"]["coaches"].find { _1["id"] == @coach.id }
    assert_equal [ "waiting", false, %w[missing missing] ], [ sara["approval"]["status"], sara["approval"]["complete"], sara["approval"]["documents"].map { _1["status"] } ]

    add_file(LIFEGUARD)
    assert_response :created
    assert_not approval["complete"]
    add_file(INSTRUCTOR)
    assert approval["complete"]
    assert_equal [ @coach.id ], Admin::CoachApprovalQueue.queue.to_check.map(&:id)

    assert_not takes?
    BOTH.each { decide(:approve, file(_1)) }
    assert takes?
    assert_equal [ "sport_opened: swimming" ], pushes
    assert_equal [ "package" ], Admin::ProviderGoLive.missing(@provider)
    decision.approve!(coach: @coach, admin: @admin)
    assert takes?
    assert_equal [ "sport_opened: swimming", "approved" ], pushes
    assert_equal [ @owner.id, @owner.id ], emails
  end

  test "two bad files are one message with both reasons, and the owner sends the coach again, files or not" do
    BOTH.each { add_file(_1) }
    decide(:reject, file(LIFEGUARD), reason: "Blurry")
    decide(:reject, file(INSTRUCTOR), reason: "Expired")
    assert_empty pushes
    decision.reject!(coach: @coach, admin: @admin, reason: decision.suggested_reason(documents_of(@coach)))
    assert_equal [ "rejected" ], pushes
    assert_equal "Lifeguard card: Blurry\nSwim instructor card: Expired", @coach.reload.approval_reason

    # A3: sent again without new files (the academy's set is what clients wait for); then the files are replaced.
    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :success
    assert_equal "waiting", approval["status"]
    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :conflict
    BOTH.each { add_file(_1) }
    assert_equal 2, files.count
  end

  test "sending a coach again answers with the academy's set as it is after the send" do
    BOTH.each { add_file(_1) }
    decision.reject!(coach: @coach, admin: @admin, reason: "Unclear")
    # Rejected, Sara holds no set; sent again, her two waiting files are the academy's uploaded set.
    assert_nil ProviderApp::CoachDocumentsDto.load([ @coach.reload ]).for(@coach).sets.dig(sport_id("swimming"), :holder_id)

    post "/provider/coaches/#{@coach.id}/send", headers: @auth
    assert_response :success
    assert_equal [ { "sport" => "swimming", "uploaded" => true, "approved" => false, "holderId" => @coach.id } ], approval["academySets"]
  end

  test "a new file waits beside the approved one, which clients keep until it is approved" do
    BOTH.each { |k| add_file(k); decide(:approve, file(k)) }
    decision.approve!(coach: @coach, admin: @admin)
    add_file(LIFEGUARD)
    assert_equal [ "waiting", true ], approval["documents"].first.values_at("status", "hasApproved")
    assert takes?
    decide(:reject, waiting, reason: "Blurry")
    assert takes?
    assert_equal "file_rejected: Lifeguard card", pushes.last
    add_file(LIFEGUARD)
    decide(:approve, waiting)
    assert_equal 2, files.count
    assert takes?
  end

  test "only the owner, only their own coach, only a document that is asked for, only a photo when clients see it" do
    other = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@coach.id)}" }
    add_file(LIFEGUARD, headers: other)
    assert_response :forbidden
    post "/provider/coaches/#{SecureRandom.uuid}/send", headers: @auth
    assert_response :not_found
    add_file(LIFEGUARD, upload("%PDF-1.7 not a photo", type: "application/pdf", name: "a.pdf"))
    assert_response :bad_request
    give_sports(@coach, "tennis")
    add_file(LIFEGUARD)
    assert_response :not_found
  end

  test "while the academy is reviewed only a rejected coach can be changed" do
    @provider.update!(status: "pending_review")
    patch "/provider/coaches/#{@coach.id}", params: { name: "Sara F" }, headers: @auth, as: :json
    assert_response :conflict
    @coach.update!(approval_status: "rejected", approval_reason: "Full name please")
    patch "/provider/coaches/#{@coach.id}", params: { name: "Sara Fathy Ali" }, headers: @auth, as: :json
    assert_response :success
  end

  test "a coach is never added without man or woman, and it can't be cleared" do
    body = { name: "Omar", phone: "01012345678", country: "EG", sports: %w[tennis], branchIds: [ @branch.id ] }
    post "/provider/coaches", params: body, headers: @auth, as: :json
    assert_response :bad_request
    @coach.update!(gender: "female")
    patch "/provider/coaches/#{@coach.id}", params: { gender: nil }, headers: @auth, as: :json
    assert_response :bad_request
  end

  test "somebody new on a removed coach's number starts again" do
    add_file(LIFEGUARD)
    @coach.update!(status: "removed", approval_status: "approved")
    give_sports(@coach)
    coach = ProviderApp::AcademyCoaches.add!(@provider, name: "New Person", phone: @coach.phone, sports: %w[swimming], details: { gender: "male" })
    assert_equal [ @coach.id, "waiting", 0 ], [ coach.id, coach.approval_status, files.count ]
  end

  test "a session for a waiting coach is kept, with nobody put in it or told" do
    attrs = { branch_id: @branch.id, coach_id: @coach.id, kind: "private", starts_at: 2.days.from_now.change(min: 0), ends_at: 2.days.from_now.change(min: 0) + 1.hour, capacity: 1, audience: "mixed", sport_id: sport_id("swimming") }
    @coach.coach_branches.create!(branch: @branch)
    error = assert_raises(ApiError) { ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs, created_by: @owner, client_id: SecureRandom.uuid) }
    assert_equal "coach not approved", error.message
    assert_equal 0, ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs, created_by: @owner)[:notified]
  end

  test "social links are saved for the owner and turn into links only on their own sites" do
    patch "/provider/social-links", params: { instagram: " @bluewave.swim ", facebook: "", tiktok: nil }, headers: @auth, as: :json
    assert_response :success
    assert_equal({ "instagram" => "@bluewave.swim", "facebook" => nil, "tiktok" => nil }, response.parsed_body["data"]["provider"]["socialLinks"])
    links = ProviderApp::SocialLinks
    assert_equal "https://www.instagram.com/bluewave.swim", links.url("instagram", "@bluewave.swim")
    assert_equal "https://m.facebook.com/wave?id=1", links.url("facebook", "m.facebook.com/wave?id=1")
    assert_nil links.url("tiktok", "https://evil.example/x")
    assert_nil links.url("instagram", "javascript:alert(1)")
    assert_nil links.url("instagram", "https://evilinstagram.com/x")
  end

  test "a branch keeps what its pool is like, and only known things" do
    patch "/provider/branches/#{@branch.id}", params: { poolFeatures: %w[children heated], poolNote: " 29 degrees " }, headers: @auth, as: :json
    assert_response :success
    assert_equal [ %w[heated children], "29 degrees" ], response.parsed_body["data"]["branch"].values_at("poolFeatures", "poolNote")
    patch "/provider/branches/#{@branch.id}", params: { poolFeatures: %w[sharks] }, headers: @auth, as: :json
    assert_response :bad_request
  end

  test "an approved coach's new file is in the team's list again, and the owner hears when the team adds the last one" do
    @coach.update!(approval_status: "approved")
    give_sports(@coach, "tennis", "swimming")
    assert_empty Admin::CoachApprovalQueue.waiting
    add_file(LIFEGUARD)
    assert_equal [ @coach.id ], Admin::CoachApprovalQueue.queue.to_check.map(&:id)
    decide(:approve, file(LIFEGUARD))
    assert_empty Admin::CoachApprovalQueue.waiting
    assert_empty pushes
    team_adds(swimming(INSTRUCTOR))
    assert_equal [ "sport_opened: swimming" ], pushes
  end

  test "the owner isn't told clients can book while something else is missing" do
    give_sports(@coach, "tennis")
    rule!
    decision.approve!(coach: @coach, admin: @admin)
    assert_equal({ "standing" => "gaps" }, notices.last.payload["facts"])
  end

  # ---- Files

  test "every kind of file for a document clients don't see; a photo only for one they do" do
    papers = sport_document("First aid", sport: "swimming")
    [ [ photo, "image/png" ], [ upload(jpeg(90, 90)), "image/jpeg" ], [ upload(webp(90, 90), type: "image/webp"), "image/webp" ], [ pdf, "application/pdf" ] ].each do |file, mime|
      add_file(papers, file)
      assert_response :created, mime
      assert_equal mime, files.find_by(sport_document: papers).file_mime
    end
    assert_equal [ "certificate.pdf", 22 ], files.find_by(sport_document: papers).then { [ _1.original_filename, _1.byte_size ] }
    entry = approval["documents"].find { _1["documentId"] == papers.id }
    assert_equal [ true, "waiting", { "en" => "First aid", "ar" => "ع First aid" } ], entry.values_at("isPdf", "status", "name")

    { "a PDF named .jpg" => [ LIFEGUARD, pdf(name: "card.jpg") ], "too narrow" => [ LIFEGUARD, upload(png(400, 300), type: "image/png") ],
      "over 5 MB" => [ LIFEGUARD, upload(png(800, 500) + ("\x00" * 5_000_000), type: "image/png") ],
      "not a photo or PDF" => [ papers, upload("hello there, I am text", type: "image/png") ], "empty" => [ papers, upload("", type: "image/png") ],
      "over 10 MB" => [ papers, pdf("%PDF-" + ("x" * 10_000_000)) ], "nothing" => [ papers, nil ] }.each do |what, (document, file)|
      add_file(document, file)
      assert_equal [ 400, "invalid file" ], [ response.status, response.parsed_body["error"] ], what
    end
  end

  test "a file is replaced with its stored copy; an approved one stays; a failed save leaves nothing behind" do
    add_file(LIFEGUARD)
    first = file(LIFEGUARD)
    add_file(LIFEGUARD)
    assert_equal 1, files.count
    assert_raises(Storage::NotFound) { Storage.current.read(first.file_key) }
    kept = file(LIFEGUARD)
    decide(:approve, kept)
    add_file(LIFEGUARD)
    assert_equal %w[approved waiting], files.pluck(:status).sort
    assert Storage.current.read(kept.file_key)

    stored = []
    put = Storage.current.method(:put)
    storage = Storage.current
    swap_method(Storage, :current, -> { storage }) do
      swap_method(storage, :put, ->(key, *rest, **more) { stored << key; put.call(key, *rest, **more) }) do
        swap_method(ProviderApp::SportFileWriter, :save!, ->(_) { raise "down" }) { assert_raises(RuntimeError) { team_adds(swimming(INSTRUCTOR)) } }
      end
    end
    assert_equal 1, stored.size
    assert_raises(Storage::NotFound) { storage.read(stored.first) }
  end

  test "only their own coach's file can be opened, and it is never kept by the browser" do
    add_file(LIFEGUARD)
    get "/provider/coaches/#{@coach.id}/sport-document-files/#{waiting.id}", headers: @auth
    assert_equal [ 200, "image/png", "no-store" ], [ response.status, response.media_type, response.headers["Cache-Control"] ]
    get "/provider/coaches/#{member("Other").id}/sport-document-files/#{waiting.id}", headers: @auth
    assert_response :not_found
    elsewhere = Provider.create!(kind: "academy", name: "Elsewhere", status: "approved")
    stranger = elsewhere.gym_users.create!(name: "Stranger", phone: "+201088888888", status: "active", is_owner: true, coaches: false, password_hash: "x")
    get "/provider/coaches/#{@coach.id}/sport-document-files/#{waiting.id}", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(stranger.id)}" }
    assert_response :not_found
  end

  test "open while the academy is filled in, reviewed or approved, and closed otherwise" do
    { "incomplete" => 201, "pending_review" => 201, "approved" => 201, "suspended" => 409 }.each do |status, code|
      @provider.update!(status: status)
      add_file(LIFEGUARD)
      assert_equal code, response.status, status
    end
  end

  # A3: a new coach is the team's to check from the start, documents or not; an approved coach's new file starts it again.
  test "it is CoachNa's turn from when the coach is added, or a new file of an approved coach" do
    since = -> { @coach.reload.approval_waiting_since }
    start = since.()
    later = -> { travel 1.hour; @auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" } }
    later.()
    add_file(LIFEGUARD)
    later.()
    add_file(INSTRUCTOR)
    assert_equal start, since.()
    @coach.update!(approval_status: "approved")
    later.()
    add_file(LIFEGUARD)
    assert_in_delta Time.current, since.(), 1
  end

  test "the app can ask what every sport needs" do
    sport_document("First aid")
    get "/provider/sport-documents", headers: @auth
    assert_equal [ "Lifeguard card", "Swim instructor card", "First aid" ], response.parsed_body["data"]["documents"].map { _1["name"]["en"] }
  end

  # ---- Decisions

  def ready!
    BOTH.each { |name| add_file(name); decide(:approve, file(name)) }
    decision.approve!(coach: @coach, admin: @admin)
    @coach.reload
  end

  test "two sports, one document missing: the other sport stays open, and removing the document opens it at once" do
    ready!
    give_sports(@coach, "swimming", "football")
    papers = sport_document("First aid")
    open = ->(sport) { ProviderApp::SportDocumentService.takes_clients?(@provider, @coach.id, sport && sport_id(sport)) }
    assert_equal [ true, false ], [ open.("swimming"), open.("football") ]
    assert_equal [ "First aid" ], documents_of(@coach).waiting_for.map { _1.document.name_en }
    papers.update!(archived_at: Time.current)
    assert open.("football") && documents_of(@coach).complete?
  end

  test "an approval is taken back: the sport closes, the owner reads why, and a new file opens it again" do
    ready!
    assert_raises(decision::Error) { decide(:reject, file(LIFEGUARD), reason: " ") }
    decide(:reject, file(LIFEGUARD), reason: "It is not yours")
    assert_not takes?
    assert_equal [ "rejected", "It is not yours", @admin.id ], file(LIFEGUARD).then { [ _1.status, _1.rejection_reason, _1.decided_by ] }
    assert_equal "file_rejected: Lifeguard card", pushes.last
    assert_equal({ "reason" => "It is not yours" }, notices.last.payload["facts"])
    add_file(LIFEGUARD)
    decide(:approve, waiting)
    assert takes?
    assert_equal "sport_opened: swimming", pushes.last
  end

  test "taking back an approval while a newer file waits: the old one goes, the new one waits on" do
    ready!
    add_file(LIFEGUARD)
    decide(:reject, files.find_by(sport_document: swimming, status: "approved"), reason: "False")
    assert_equal %w[waiting], files.where(sport_document: swimming).pluck(:status)
    assert_not takes?
    assert_equal "file_rejected: Lifeguard card", pushes.last
  end

  test "the owner replaced the file while the page was open, or a colleague decided: nothing is saved, and it says so" do
    add_file(LIFEGUARD)
    old = waiting
    add_file(LIFEGUARD)
    assert_match(/was replaced/, assert_raises(decision::Error) { decide(:approve, old) }.message)
    assert_equal %w[waiting], files.pluck(:status)
    version = SportDocumentFile.where(id: waiting.id).pick(Arel.sql("xmin::text"))
    seen = waiting.id
    decide(:approve, waiting)
    error = assert_raises(decision::Error) { Admin::DecideSportFileOrchestrator.call(coach: @coach, file_id: seen, version: version, decision: :reject, reason: "No", admin: @admin) }
    assert_match(/already/, error.message)
    assert_equal %w[approved], files.pluck(:status)
  end

  test "no word of clients while the academy itself is reviewed" do
    @coach.update!(approval_status: "approved")
    @provider.update!(status: "pending_review")
    BOTH.each { team_adds(swimming(_1)) }
    assert_empty pushes
  end

  test "the queue takes as many trips for one coach as for twenty" do
    count = -> { ActiveRecord::Base.uncached { trips { Admin::CoachApprovalQueue.queue }.size } }
    one = count.()
    20.times { |i| sport_file(give_sports(@provider.gym_users.create!(name: "C#{i}", phone: "+2013#{i.to_s.rjust(8, "0")}", status: "active", coaches: true, approval_status: "waiting"), "swimming"), swimming) }
    assert_equal one, count.()
    team = -> { ActiveRecord::Base.uncached { trips { get "/provider/coaches", headers: @auth }.size } }
    team.()
    many = team.()
    GymUser.where(provider_id: @provider.id, is_owner: false).where.not(id: @coach.id).delete_all
    assert_equal many, team.()
  end
end
