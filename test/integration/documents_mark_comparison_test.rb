require "test_helper"
require "support/sport_documents"
require "support/documents_mark"

# A3 Task 4: the saved mark (provider_sports.documents_approved) against option A worked out from scratch
# (test/support/documents_mark.rb), after every save of the 13 paths that can change it, through their real Ruby entry points.
# Every academy row's mark and every member's coach_takes_clients must agree with A: zero differences.
class DocumentsMarkComparisonTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark

  SPORTS = %w[swimming padel tennis football].freeze
  STATUSES = %w[active active active invited removed].freeze
  APPROVALS = %w[waiting approved approved rejected].freeze
  FILES = %i[none waiting approved approved approved rejected approved_then_rejected].freeze
  SAVES = 200
  PASSWORD_HASH = CoachApp::Password.digest("Coach@123")

  setup do
    @admin = AdminUser.create!(name: "Team", email: "cmp#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    # Tennis gets one per-coach document, football none; padel's are whatever the database has.
    sport_document("Tennis licence", sport: "tennis")
    @places = []
  end

  def sport_ids = SPORTS.map { sport_id(_1) }
  def phone = format("+2012%08d", @phone = (@phone || rand(10_000_000..80_000_000)) + 1)
  def per_coach_documents(sport) = SportDocument.active.where(sport_id: sport, from_academy_coach: true).to_a

  def assert_no_differences(what)
    marks = mark_differences_sql(@places.map(&:id))
    takes = takes_differences_sql(@places.map(&:id), sport_ids)
    assert_empty marks, "#{what}: marks differ from option A (seed #{@seed})"
    assert_empty takes, "#{what}: coach_takes_clients differs from option A (seed #{@seed})"
  end

  def refresh_all! = @places.each { refresh_mark!(_1.id) }

  # ---- Fixed cases: the cases of Task 1, one academy each.

  def fixed_place(sports: %i[swimming padel], hidden: false)
    place = give_sports(Provider.create!(kind: "academy", name: "Fixed", status: "approved", show_coaches: !hidden), *sports)
    Branch.create!(provider: place, name: "Main", status: "active")
    @places << place
    place
  end

  def fixed_member(place, sports: [], approval: "waiting", **attrs)
    member = place.gym_users.create!(name: "M", phone: phone, status: "active", approval_status: "waiting", coaches: true, **attrs)
    give_sports(member, *sports) if sports.any?
    member.update_columns(approval_status: approval)
    member
  end

  test "fixed cases" do
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    # Owner coaches and holds the set; a coach holds it, owner not coaching; nobody; split; rejected owner; hidden variants.
    a = fixed_place; fixed_member(a, sports: %i[swimming], is_owner: true).tap { swim_set!(_1) }; fixed_member(a, sports: %i[swimming padel])
    b = fixed_place; fixed_member(b, is_owner: true, coaches: false); fixed_member(b, sports: %i[swimming]).tap { swim_set!(_1) }
    c = fixed_place; fixed_member(c, sports: %i[swimming]).tap { swim_set!(_1, "waiting") }
    d = fixed_place
    sara, omar = fixed_member(d, sports: %i[swimming]), fixed_member(d, sports: %i[swimming])
    sport_file(sara, swimming("Lifeguard card"), "approved")
    sport_file(omar, swimming("Swim instructor card"), "approved")
    e = fixed_place; fixed_member(e, sports: %i[swimming], is_owner: true).tap { swim_set!(_1) }.update_columns(approval_status: "rejected")
    f = fixed_place(hidden: true); fixed_member(f, is_owner: true, coaches: false); fixed_member(f, sports: %i[swimming]).tap { swim_set!(_1) }
    g = fixed_place(hidden: true); fixed_member(g, is_owner: true, coaches: false).tap { swim_set!(_1) }; fixed_member(g, sports: %i[swimming])
    h = fixed_place; fixed_member(h, sports: %i[swimming padel], approval: "rejected"); fixed_member(h, sports: %i[swimming]).tap { swim_set!(_1) }
    refresh_all!
    assert_no_differences("fixed cases")
    assert_equal [ true, true, false, false, false, false, true, true ], [ a, b, c, d, e, f, g, h ].map { swim_mark(_1) }
  end

  # ---- Random cases.

  def random_place(random)
    sports = SPORTS.sample(random.rand(1..4), random: random)
    place = give_sports(Provider.create!(kind: "academy", name: "Random", status: "approved", show_coaches: random.rand < 0.8), *sports)
    Branch.create!(provider: place, name: "Main", status: "active")
    owner = place.gym_users.create!(name: "Owner", phone: phone, status: "active", approval_status: "waiting", is_owner: true,
                                    coaches: random.rand < 0.5, password_hash: PASSWORD_HASH)
    give_sports(owner, *sports.sample(random.rand(1..sports.size), random: random)) if owner.coaches
    owner.update_columns(approval_status: APPROVALS.sample(random: random))
    random.rand(0..8).times do
      member = place.gym_users.create!(name: "Coach", phone: phone, status: "active", approval_status: "waiting", coaches: true, password_hash: PASSWORD_HASH)
      give_sports(member, *sports.sample(random.rand(1..[ sports.size, 2 ].min), random: random))
      member.update_columns(status: STATUSES.sample(random: random), approval_status: APPROVALS.sample(random: random))
    end
    place.gym_users.each { |member| random_files(member, place, random) }
    @places << place
  end

  def random_files(member, place, random)
    sports = member.is_owner ? place.sport_ids : member.sport_ids
    sports.flat_map { per_coach_documents(_1) }.each do |document|
      case (state = FILES.sample(random: random))
      when :none then nil
      when :approved_then_rejected
        sport_file(member, document, "approved", created_at: 2.days.ago)
        sport_file(member, document, "rejected")
      else sport_file(member, document, state.to_s)
      end
    end
  end

  def member(random, **where) = GymUser.where(provider_id: @places.map(&:id)).where(where).order(:id).to_a.sample(random: random)

  # Most of the time someone whose loss changes an answer: a holder of an approved set at an academy whose mark is true.
  def holder_or_member(random, **where)
    holders = GymUser.where(provider_id: @places.map(&:id)).where(where).where(<<~SQL).order(:id).to_a
      EXISTS (SELECT 1 FROM coach_sports cs JOIN provider_sports ps ON ps.provider_id = gym_users.provider_id AND ps.sport_id = cs.sport_id AND ps.documents_approved
              WHERE cs.gym_user_id = gym_users.id
                AND NOT EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = cs.sport_id AND d.archived_at IS NULL AND d.from_academy_coach
                                  AND NOT EXISTS (SELECT 1 FROM sport_document_files f WHERE f.gym_user_id = gym_users.id AND f.sport_document_id = d.id AND f.status = 'approved')))
    SQL
    holders.any? && random.rand < 0.7 ? holders.sample(random: random) : member(random, **where)
  end

  # One save of the 12 paths, through its real entry point. Truthy when it saved; nil when there was nothing to do or it was
  # refused (ApiError and the like are part of life).
  def random_save(random)
    path = random.rand(1..13)
    yield path
    case path
    when 1 # upload: the owner's (waiting) or the team's (approved at once)
      coach = member(random, status: %w[active invited])
      document = coach && (coach.is_owner ? coach.provider.sport_ids : coach.sport_ids).flat_map { per_coach_documents(_1) }.sample(random: random)
      return unless document

      input = ProviderApp::SportFileInputValidator.call!(photo)
      ProviderApp::AddSportFileOrchestrator.call(coach: coach, document_id: document.id, input: input, by_admin: (@admin if random.rand < 0.5))
    when 2 # the team approves or rejects a file
      file = SportDocumentFile.where(provider_id: @places.map(&:id)).where.not(status: "rejected").order(:id).to_a.sample(random: random)
      return unless file

      kind = file.status == "waiting" && random.rand < 0.6 ? :approve : :reject
      version = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
      Admin::DecideSportFileOrchestrator.call(coach: file.gym_user, file_id: file.id, version: version, decision: kind, admin: @admin, reason: "Blurry")
    when 3 # a rejected coach is sent again
      coach = member(random, approval_status: "rejected")
      coach && ProviderApp::SportFileWriter.send_again!(coach.id, provider_id: coach.provider_id, now: Time.current)
    when 4 # the team rejects a coach
      coach = holder_or_member(random, approval_status: %w[waiting approved], status: %w[active invited])
      coach && Admin::CoachApprovalDecision.reject!(coach: coach, admin: @admin, reason: "No")
    when 5, 7 # a coach added, or a removed one added again (starts over)
      place = @places.sample(random: random)
      again = GymUser.where(provider_id: place.id, status: "removed").order(:id).to_a.sample(random: random)
      ProviderApp::AcademyCoaches.add!(place, name: "New", phone: again&.phone || phone, sports: place.sport_keys.sample(random.rand(1..place.sport_keys.size), random: random),
                                              details: { gender: "female" })
    when 6 # a coach's sports, or the owner's coaching
      coach = member(random, status: %w[active invited])
      return unless coach

      place = coach.provider
      if coach.is_owner
        coaching = !coach.coaches
        ProviderApp::AcademyCoaches.update!(place, coach, coaches: coaching, sports: coaching ? place.sport_keys.first(1) : ProviderApp::AcademyCoaches::KEEP)
      else
        ProviderApp::AcademyCoaches.update!(place, coach, sports: place.sport_keys.sample(random.rand(1..place.sport_keys.size), random: random))
      end
    when 8 # a coach removed
      coach = holder_or_member(random, is_owner: false, status: %w[active invited])
      coach && ProviderApp::RemoveCoachOrchestrator.call(provider: coach.provider, coach: coach).nil? # nil = removed
    when 9 # a coach deletes their account
      coach = holder_or_member(random, is_owner: false, status: "active")
      coach && ProviderApp::DeleteAccountOrchestrator.call(user: coach, input: ProviderApp::DeleteAccountInputValidator.call!({ password: "Coach@123" }))
    when 10 # the academy's sport list
      place = @places.sample(random: random).reload
      ProviderApp::SessionSport.save_list!(place, (place.sport_ids + SPORTS.sample(random.rand(0..2), random: random).map { sport_id(_1) }).uniq.sample(random.rand(1..4), random: random))
    when 11 # coaches shown or hidden
      place = @places.sample(random: random)
      version = Provider.where(id: place.id).pick(Arel.sql("xmin::text"))
      ProviderApp::CoachVisibilityWriter.save!(provider_id: place.id, version: version, show: random.rand < 0.5)
      true
    when 13 # review I1: the team approves a coach it had rejected (a holder again)
      coach = member(random, approval_status: "rejected", status: %w[active invited])
      coach && Admin::CoachApprovalDecision.approve!(coach: coach, admin: @admin)
    when 12 # the admin adds or removes a per-coach document
      added = SportDocument.active.where("name_en LIKE 'Extra %'").order(:id).to_a
      if added.any? && random.rand < 0.5
        document = added.sample(random: random)
        Admin::SportDocumentWriter.remove!(document.id, sport_id: document.sport_id, now: Time.current) || nil
      else
        sport = Sport.find_by!(key: SPORTS.sample(random: random))
        name = "Extra #{SecureRandom.hex(3)}"
        input = Admin::SportDocumentInputValidator.call!({ name_en: name, name_ar: "إضافي #{name}", from: %w[academy_coach] }, sport: sport)
        Admin::AddSportDocumentOrchestrator.call(input)
        true
      end
    end
  rescue ApiError, Admin::CoachApprovalDecision::Error, ProviderApp::CoachVisibilityWriter::Changed, ActiveRecord::RecordInvalid
    nil
  end

  test "random cases, then 200 random saves through the 13 paths" do
    @seed = (ENV["MARK_SEED"] || Random.new_seed % 1_000_000).to_i
    random = Random.new(@seed)
    30.times { random_place(random) }
    refresh_all!
    assert_no_differences("random start")
    saved = Hash.new(0)
    SAVES.times do |step|
      name = nil
      done = random_save(random) { |path| name = path } # no wrapper: each path brings its own transaction
      saved[name] += 1 if done
      assert_no_differences("save #{step}, path #{name}")
    end
    assert_equal (1..13).to_a, saved.keys.sort, "every path saved at least once (seed #{@seed}): #{saved.sort.to_h}"
  end

  # Review M3: cases written from the spec's words, checked with coach_takes_clients only (no option-A helper).
  test "spec cases: hidden means the owner only; removed or rejected never hold; the owner holds for any offered sport; no documents is open" do
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    takes = ->(place, coach, sport = "swimming") { takes_clients_sql(place.id, coach.id, sport_id(sport)) }
    # Coaches hidden, Omar holds the approved set, the owner none: closed; shown again: open.
    a = fixed_place
    owner = fixed_member(a, is_owner: true, coaches: false)
    omar = fixed_member(a, sports: %i[swimming]).tap { swim_set!(_1) }
    sara = fixed_member(a, sports: %i[swimming])
    ProviderApp::CoachVisibilityWriter.save!(provider_id: a.id, version: Provider.where(id: a.id).pick(Arel.sql("xmin::text")), show: false)
    assert_not takes.(a, sara)
    ProviderApp::CoachVisibilityWriter.save!(provider_id: a.id, version: Provider.where(id: a.id).pick(Arel.sql("xmin::text")), show: true)
    assert takes.(a, sara)
    # A removed holder never holds; a rejected one neither.
    ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(a.id), coach: GymUser.find(omar.id))
    assert_not takes.(a, sara)
    b = fixed_place
    rejected = fixed_member(b, sports: %i[swimming]).tap { swim_set!(_1) }
    kim = fixed_member(b, sports: %i[swimming])
    Admin::CoachApprovalDecision.reject!(coach: GymUser.find(rejected.id), admin: @admin, reason: "No")
    assert_not takes.(b, kim)
    assert_not takes.(b, rejected)
    # Coaches hidden: the owner holds the set of any sport the academy offers, teaching it or not.
    c = fixed_place(hidden: true)
    boss = fixed_member(c, is_owner: true) # coaches (owner must coach to hide), teaches nothing yet
    lina = fixed_member(c, sports: %i[swimming])
    SportDocument.active.where(sport_id: sport_id("swimming"), from_academy_coach: true).order(:name_en).each do |document|
      input = ProviderApp::SportFileInputValidator.call!(photo)
      ProviderApp::AddSportFileOrchestrator.call(coach: GymUser.find(boss.id), document_id: document.id, input: input, by_admin: @admin)
    end
    assert takes.(c, lina)
    # A sport without required documents is open to every coach who isn't rejected, nobody holding anything.
    assert takes.(c, fixed_member(c, sports: %i[padel]), "padel")
    owner.reload
  end
end
