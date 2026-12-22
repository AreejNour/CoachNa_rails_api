require "test_helper"
require "support/notify_compare"
require "support/sport_documents"
require "support/old_notify/provider_decision"
require "support/old_notify/provider_document_review"
require "support/old_notify/coach_approval_decision"
require "support/old_notify/decide_sport_file_orchestrator"
require "support/old_notify/add_sport_file_orchestrator"
require "support/old_notify/add_sport_document_orchestrator"
require "support/old_notify/activation"

# TEMPORARY (notification service, Task 14a; remove in Task 15). Places and academy coaches (R8-R14) the old way (pushes, in-app rows
# and emails written by Rails, test/support/old_notify/) against the new way (`notify` rows, Node's src/notify/catalog/places.ts),
# both sent through the real Node workers with every outside sender captured. Any difference fails.
# Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class PlacesCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase
  include SportDocuments

  # What each family's caller changes, parents first.
  DECISION_TOUCHES = %w[providers provider_status_changes documents].freeze
  FILE_TOUCHES = %w[gym_users sport_document_files].freeze

  # ---- building blocks, on the compare database (committed) ----

  def phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"
  def tag = SecureRandom.hex(3)

  def device(owner_id, language)
    DeviceToken.create!(owner_type: "provider", owner_id: owner_id, token: "ExponentPushToken[cmp-#{SecureRandom.uuid}]", platform: "android", language: language)
  end

  def admin = AdminUser.create!(email: "cmp-#{tag}@coachna.app", name: "Team", password: "Secret123")

  # A place and its owner. `languages`: the owner's phones (at least one, so every case delivers something); `email`: or none.
  def make_place(kind: "academy", status: "pending_review", owner: "Hana Adel", email: true, languages: %w[ar])
    t = tag
    place = Provider.create!(name: "Cmp #{kind} #{t}", kind: kind, status: status)
    boss = GymUser.create!(provider: place, name: owner, phone: phone, password_hash: "x", is_owner: true, status: "active",
                           email: ("cmp-#{t}@example.com" if email))
    languages.each { device(boss.id, _1) }
    { place: place, owner: boss }
  end

  # A sport of this test's own, with `documents` it asks academy coaches for: no other place on the shared database has it.
  def new_sport(documents: 2, name: "Padel")
    t = tag
    sport = Sport.create!(key: "cmp_#{t}", name_en: "#{name} #{t}", name_ar: "بادل #{t}", position: 900)
    docs = documents.times.map { SportDocument.create!(sport_id: sport.id, name_en: "Card #{_1} #{t}", name_ar: "بطاقة #{_1} #{t}", from_academy_coach: true) }
    [ sport, docs ]
  end

  # An academy (approved unless said) with a coach, Sara, of a new sport. `files`: the status of her file for each document (nil = none).
  def academy_coach(status: "approved", approval: "waiting", files: %w[approved approved], name: "Sara Fathy", **owner)
    at = make_place(kind: "academy", status: status, **owner)
    sport, docs = new_sport(documents: files.size)
    ProviderSport.create!(provider_id: at[:place].id, sport_id: sport.id)
    coach = GymUser.create!(provider: at[:place], name: name, phone: phone, password_hash: "x", status: "active", coaches: true, approval_status: approval)
    CoachSport.create!(gym_user_id: coach.id, sport_id: sport.id)
    docs.zip(files).each { |doc, s| sport_file(coach, doc, s) if s }
    { **at, sport: sport, docs: docs, coach: coach }
  end

  # What an approved coach still needs: :academy_waits (the place waits), :no_times, :gaps (no package), :open.
  def coach_standing(standing, **owner)
    at = academy_coach(status: standing == :academy_waits ? "pending_review" : "approved", **owner)
    return at if %i[academy_waits no_times].include?(standing)

    branch = Branch.create!(provider: at[:place], name: "Pool #{tag}", status: "active")
    AvailabilityRule.create!(provider: at[:place], branch: branch, coach: at[:coach], kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00",
                             capacity: 8, published: true, sport_id: at[:sport].id)
    ProviderPackage.create!(provider: at[:place], name: "Eight", duration_days: 30, price_piastres: 10_000, session_count: 8, booking_type: "group") if standing == :open
    at
  end

  def version(file) = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
  def file_of(at, doc) = SportDocumentFile.where(gym_user_id: at[:coach].id, sport_document_id: doc.id).order(:created_at).last

  # ---- the callers, the old way or the new ----

  def decide_place(mode, ctx)
    decision = mode == :old ? Admin::OldNotify::ProviderDecision : Admin::ProviderDecision
    args = ctx[:action] == :approve! ? { commission: "15" } : { reason: ctx[:reason] }
    decision.public_send(ctx[:action], provider: Provider.find(ctx[:place].id), admin: ctx[:admin], **args)
  end

  def reject_document(mode, ctx)
    review = mode == :old ? Admin::OldNotify::ProviderDocumentReview : Admin::ProviderDocumentReview
    review.reject!(document: Document.find(ctx[:document].id), reason: ctx[:reason])
  end

  def decide_coach(mode, ctx)
    decision = mode == :old ? Admin::OldNotify::CoachApprovalDecision : Admin::CoachApprovalDecision
    coach = GymUser.find(ctx[:coach].id)
    ctx[:reason] ? decision.reject!(coach: coach, admin: ctx[:admin], reason: ctx[:reason]) : decision.approve!(coach: coach, admin: ctx[:admin])
  end

  # The team decides on one of the coach's files (`ctx[:file]`), as the admin page does.
  def decide_file(mode, ctx)
    orchestrator = mode == :old ? Admin::OldNotify::DecideSportFileOrchestrator : Admin::DecideSportFileOrchestrator
    file = ctx[:file]
    orchestrator.call(coach: GymUser.find(ctx[:coach].id), file_id: file.id, version: version(file), decision: ctx[:decision], reason: ctx[:reason], admin: ctx[:admin])
  end

  # The team adds the coach's file for `ctx[:document]` itself.
  def team_adds(mode, ctx)
    orchestrator = mode == :old ? ProviderApp::OldNotify::AddSportFileOrchestrator : ProviderApp::AddSportFileOrchestrator
    orchestrator.call(coach: GymUser.find(ctx[:coach].id), document_id: ctx[:document].id, input: ProviderApp::SportFileInputValidator.call!(photo),
                      by_admin: ctx[:admin])
  end

  def add_document(mode, ctx)
    orchestrator = mode == :old ? Admin::OldNotify::AddSportDocumentOrchestrator : Admin::AddSportDocumentOrchestrator
    input = Admin::SportDocumentInputValidator.call!({ name_en: ctx[:name_en], name_ar: ctx[:name_ar], from: %w[academy_coach] }, sport: Sport.find(ctx[:sport].id))
    orchestrator.call(input)
  end

  def joined(mode, ctx)
    coach = GymUser.find(ctx[:coach].id)
    mode == :old ? ProviderApp::OldNotify::Activation.tell_owner!(coach) : ProviderApp::Activation.send(:tell_owner!, coach)
  end

  def same!(name, how, touches: [], expect:, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: touches, expect: expect) { |mode, ctx| send(how, mode, ctx) }
  end

  # ---- R8: the team's decision on a place ----

  test "approved, nothing set up yet: several things missing" do
    same!("place_approved_several", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      { **make_place, action: :approve!, admin: admin }
    end
  end

  test "approved, only the weekly times missing" do
    same!("place_approved_times", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 2, email: 1 }) do
      at = make_place(kind: "trainer", languages: %w[ar en])
      Branch.create!(provider: at[:place], name: "Main", status: "active")
      ProviderPackage.create!(provider: at[:place], name: "Eight", duration_days: 30, price_piastres: 10_000, session_count: 8, booking_type: "group")
      { **at, action: :approve!, admin: admin }
    end
  end

  test "a gym approved: push and email, no in-app row, never told it is hidden" do
    same!("place_approved_gym", :decide_place, touches: DECISION_TOUCHES, expect: { push: 1, email: 1 }) do
      { **make_place(kind: "gym", languages: %w[en]), action: :approve!, admin: admin }
    end
  end

  test "needs changes, with a reason" do
    same!("place_needs_changes", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      { **make_place(languages: %w[en]), action: :request_changes!, reason: "Upload a clear <ID> & a \"logo\"", admin: admin }
    end
  end

  test "rejected, the reason in Arabic over two lines" do
    same!("place_rejected", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      { **make_place(owner: "منى علي"), action: :reject!, reason: "الصورة غير واضحة\nأعد الرفع", admin: admin }
    end
  end

  test "suspended" do
    same!("place_suspended", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      { **make_place(status: "approved"), action: :suspend!, reason: "Complaints", admin: admin }
    end
  end

  test "reactivated" do
    same!("place_reactivated", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      { **make_place(kind: "trainer", status: "suspended", languages: %w[en]), action: :reactivate!, reason: "Sorted out", admin: admin }
    end
  end

  test "deactivated, an owner without an email" do
    same!("place_deactivated", :decide_place, touches: DECISION_TOUCHES, expect: { inApp: 1, push: 1 }) do
      { **make_place(status: "approved", email: false), action: :deactivate!, reason: "Closed", admin: admin }
    end
  end

  # ---- R9: a document of the place rejected ----

  test "a document of the place rejected" do
    same!("place_document_rejected", :reject_document, touches: %w[documents], expect: { inApp: 1, push: 2 }) do
      at = make_place(languages: %w[ar en])
      document = Document.create!(provider: at[:place], kind: "certification", name: "CPR", file_path: "/nowhere", status: "pending")
      { **at, document: document, reason: "Blurry" }
    end
  end

  # ---- R10: an academy's coach approved or rejected ----

  %i[academy_waits no_times gaps open].each do |standing|
    test "an academy coach approved: #{standing}" do
      same!("coach_approved_#{standing}", :decide_coach, touches: FILE_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
        { **coach_standing(standing), admin: admin }
      end
    end
  end

  test "an academy coach rejected, with a reason" do
    same!("coach_rejected", :decide_coach, touches: FILE_TOUCHES, expect: { inApp: 1, push: 2, email: 1 }) do
      { **academy_coach(files: %w[rejected approved], languages: %w[en ar]), reason: "Card 0: Blurry\n<b>Card 1</b>: expired", admin: admin }
    end
  end

  # ---- R11: a sport opened for an approved coach ----

  test "a sport opened: the team approves the coach's last file" do
    same!("coach_sport_opened", :decide_file, touches: FILE_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      at = academy_coach(approval: "approved", files: %w[approved waiting])
      { **at, file: file_of(at, at[:docs].last), decision: :approve, admin: admin }
    end
  end

  test "a sport opened: the team adds the coach's last file itself" do
    same!("coach_sport_opened_by_team", :team_adds, touches: FILE_TOUCHES, expect: { inApp: 1, push: 1 }) do
      at = academy_coach(approval: "approved", files: [ "approved", nil ], email: false)
      { **at, document: at[:docs].last, admin: admin }
    end
  end

  # ---- R12: a file rejected ----

  test "a file of an approved coach rejected, with a reason" do
    same!("coach_file_rejected", :decide_file, touches: FILE_TOUCHES, expect: { inApp: 1, push: 1, email: 1 }) do
      at = academy_coach(approval: "approved", name: "Omar  El-Sayed")
      { **at, file: file_of(at, at[:docs].first), decision: :reject, reason: "Not yours & expired", admin: admin }
    end
  end

  # ---- R13: a sport asks for a new document ----

  test "a new document, told to the owner of every academy with the sport" do
    same!("sport_document_added", :add_document, touches: %w[sport_documents], expect: { inApp: 3, push: 4 }) do
      sport, = new_sport(documents: 0, name: "Rowing")
      told = [ make_place(status: "approved"), make_place(status: "incomplete", languages: %w[en ar]), make_place(owner: "Nour") ]
      left_out = [ make_place(status: "suspended"), make_place(kind: "trainer", status: "approved") ]
      (told + left_out).each { ProviderSport.create!(provider_id: _1[:place].id, sport_id: sport.id) }
      { sport: sport, name_en: "First aid #{tag}", name_ar: "إسعافات أولية #{tag}" }
    end
  end

  # ---- R14: a coach joined ----

  test "a coach joined the academy" do
    same!("coach_joined", :joined, expect: { inApp: 1, push: 1 }) do
      at = make_place(status: "approved")
      { **at, coach: GymUser.create!(provider: at[:place], name: "Lina Adel", phone: phone, password_hash: "x", status: "active") }
    end
  end

  test "a gym's staff member joined: a push only" do
    same!("coach_joined_gym", :joined, expect: { push: 2 }) do
      at = make_place(kind: "gym", status: "approved", languages: %w[ar en])
      { **at, coach: GymUser.create!(provider: at[:place], name: "Ali", phone: phone, password_hash: "x", status: "active") }
    end
  end

  # ---- 30 random ----

  NAMES = [ "Hana Adel", "  Nour  ", "منى علي", "Karim", "Omar  El-Sayed" ].freeze
  REASONS = [ "Blurry", "صورة غير واضحة", "  spaced   out  ", "<b>x</b> & \"y\"", "Line one\nLine two" ].freeze
  LANGUAGES = [ %w[ar], %w[en], %w[ar en] ].freeze
  PLACE_STEPS = {
    approve!: "pending_review", request_changes!: "pending_review", reject!: "pending_review",
    suspend!: "approved", reactivate!: "suspended", deactivate!: "suspended"
  }.freeze

  # One notice of a random family, from a seeded generator: [ name, caller, touches, setup ].
  def random_case(rng)
    owner = { owner: NAMES.sample(random: rng), email: rng.rand < 0.7, languages: LANGUAGES.sample(random: rng) }
    reason = REASONS.sample(random: rng)
    case %i[place document coach_approved coach_rejected opened opened_by_team file_rejected added joined].sample(random: rng)
    when :place
      action, status = PLACE_STEPS.to_a.sample(random: rng)
      kind = %w[academy trainer gym].sample(random: rng)
      [ :decide_place, DECISION_TOUCHES, -> { { **make_place(kind: kind, status: status, **owner), action: action, reason: reason, admin: admin } } ]
    when :document
      [ :reject_document, %w[documents], lambda {
        at = make_place(kind: %w[academy trainer gym].sample(random: rng), **owner)
        { **at, document: Document.create!(provider: at[:place], kind: "certification", name: "ID", file_path: "/nowhere", status: "pending"), reason: reason }
      } ]
    when :coach_approved
      standing = %i[academy_waits no_times gaps open].sample(random: rng)
      [ :decide_coach, FILE_TOUCHES, -> { { **coach_standing(standing, **owner), admin: admin } } ]
    when :coach_rejected
      [ :decide_coach, FILE_TOUCHES, -> { { **academy_coach(name: NAMES.sample(random: rng), **owner), reason: reason, admin: admin } } ]
    when :opened
      [ :decide_file, FILE_TOUCHES, lambda {
        at = academy_coach(approval: "approved", files: %w[approved waiting], name: NAMES.sample(random: rng), **owner)
        { **at, file: file_of(at, at[:docs].last), decision: :approve, admin: admin }
      } ]
    when :opened_by_team
      [ :team_adds, FILE_TOUCHES, -> { academy_coach(approval: "approved", files: [ "approved", nil ], **owner).then { { **_1, document: _1[:docs].last, admin: admin } } } ]
    when :file_rejected
      [ :decide_file, FILE_TOUCHES, lambda {
        at = academy_coach(approval: "approved", name: NAMES.sample(random: rng), **owner)
        { **at, file: file_of(at, at[:docs].sample(random: rng)), decision: :reject, reason: reason, admin: admin }
      } ]
    when :added
      [ :add_document, %w[sport_documents], lambda {
        sport, = new_sport(documents: 0)
        rng.rand(1..3).times { ProviderSport.create!(provider_id: make_place(status: "approved", **owner)[:place].id, sport_id: sport.id) }
        { sport: sport, name_en: "Doc #{tag}", name_ar: "مستند #{tag}" }
      } ]
    when :joined
      [ :joined, [], lambda {
        at = make_place(kind: %w[academy trainer gym].sample(random: rng), status: "approved", **owner)
        { **at, coach: GymUser.create!(provider: at[:place], name: NAMES.sample(random: rng), phone: phone, password_hash: "x", status: "active") }
      } ]
    end
  end

  test "30 random notices: no difference" do
    seed = Integer(ENV.fetch("NOTIFY_SEED", "20261222"))
    rng = Random.new(seed)
    30.times do |i|
      how, touches, setup = random_case(rng)
      same!("places_random_#{i}", how, touches: touches, expect: { push: 0 }, &setup)
    rescue NotifyCompare::Different => e
      raise NotifyCompare::Different, "seed #{seed}, case #{i}: #{e.message}"
    end
  end
end
