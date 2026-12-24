require "test_helper"
require "support/sport_documents"
require "support/documents_mark"

# A3 Task 3, paths 1-3: a coach's sport files and their decisions refresh the academy's saved mark, and the owner hears
# "sport opened" once, when the academy's set of the sport becomes approved.
class ProviderApp::SportFileWriterTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark

  setup do
    @admin = AdminUser.create!(name: "Team", email: "t#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming)
    @owner = member("Nour", is_owner: true, coaches: false)
    @omar = member("Omar", sports: %w[swimming])
    @sara = member("Sara", sports: %w[swimming])
  end

  def member(name, sports: [], **attrs)
    @academy.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", coaches: true, **attrs)
            .tap { give_sports(_1, *sports) if sports.any? }
  end

  def decide(coach, file, kind, reason: nil)
    version = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
    Admin::DecideSportFileOrchestrator.call(coach: GymUser.find(coach.id), file_id: file.id, version: version, decision: kind, reason: reason, admin: @admin)
  end

  def upload_card(coach, name, by_admin: nil)
    input = ProviderApp::SportFileInputValidator.call!(photo)
    ProviderApp::AddSportFileOrchestrator.call(coach: GymUser.find(coach.id), document_id: swimming(name).id, input: input, by_admin: by_admin)
  end

  def opened_notices = OutboxMessage.where(kind: "notify").where("payload->>'type' = 'academy_coach.sport_opened'")
  def takes?(coach) = takes_clients_sql(@academy.id, coach.id, sport_id("swimming"))
  def file_of(coach, name) = SportDocumentFile.where(gym_user_id: coach.id, sport_document: swimming(name)).order(:created_at).last

  test "upload after rejection keeps mark until decided" do
    swim_set!(@omar)
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
    decide(@omar, file_of(@omar, "Lifeguard card"), :reject, reason: "Blurry")
    assert_not swim_mark(@academy)
    upload_card(@omar, "Lifeguard card")
    assert_not swim_mark(@academy), "a waiting file is not approved"
    assert_not takes?(@sara)
    decide(@omar, file_of(@omar, "Lifeguard card"), :approve)
    assert swim_mark(@academy)
    assert takes?(@sara)
  end

  test "team upload completes the set and opens the sport" do
    sport_file(@omar, swimming("Lifeguard card"), "approved")
    refresh_mark!(@academy.id)
    upload_card(@omar, "Swim instructor card", by_admin: @admin)
    assert swim_mark(@academy)
    assert takes?(@sara)
    assert_equal 1, opened_notices.count
  end

  test "last approval opens sport and tells owner once" do
    sport_file(@omar, swimming("Lifeguard card"), "approved")
    last = sport_file(@omar, swimming("Swim instructor card"), "waiting")
    swim_set!(@sara, "waiting")
    refresh_mark!(@academy.id)
    assert_not takes?(@sara)
    decide(@omar, last, :approve)
    assert swim_mark(@academy)
    assert takes?(@sara), "a waiting coach without approved documents takes clients once the academy's set is approved"
    assert_equal [ { "type" => "provider", "id" => @owner.id } ], opened_notices.map { _1.payload["to"] }
    # Sara's set approved too: the sport was already open, nobody hears it again.
    SportDocumentFile.where(gym_user_id: @sara.id).order(:created_at).each { decide(@sara, _1, :approve) }
    assert_equal 1, opened_notices.count
  end

  test "rejecting holders file closes sport" do
    swim_set!(@omar)
    refresh_mark!(@academy.id)
    assert takes?(@sara)
    decide(@omar, file_of(@omar, "Swim instructor card"), :reject, reason: "Expired")
    assert_not swim_mark(@academy)
    assert_not takes?(@sara)
    assert_equal academy_set_approved_a(@academy.id, sport_id("swimming")), swim_mark(@academy)
  end

  test "rejected holder sent again counts again" do
    swim_set!(@omar)
    @omar.update_columns(approval_status: "rejected")
    refresh_mark!(@academy.id)
    assert_not swim_mark(@academy)
    assert ProviderApp::SportFileWriter.send_again!(@omar.id, provider_id: @academy.id, now: Time.current)
    assert_equal "waiting", @omar.reload.approval_status
    assert swim_mark(@academy)
    assert takes?(@sara)
  end
end
