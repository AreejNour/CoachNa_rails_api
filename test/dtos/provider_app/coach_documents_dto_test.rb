require "test_helper"
require "support/sport_documents"
require "support/trips"

class ProviderApp::CoachDocumentsDtoTest < ActiveSupport::TestCase
  include SportDocuments
  include Trips

  setup do
    @academy = Provider.new(id: SecureRandom.uuid, kind: "academy", sports: [])
    @coach = GymUser.new(id: SecureRandom.uuid, provider: @academy, sports: %w[swimming football], approval_status: "waiting")
    @list = [ doc("Lifeguard card", "swimming", clients: true), doc("First aid", "football"), doc("Belt", "martial_arts") ]
  end

  def doc(name, sport, clients: false) = SportDocument.new(id: SecureRandom.uuid, sport: sport, name_en: name, name_ar: "ع", show_to_clients: clients)
  def sent(document, status, **attrs) = SportDocumentFile.new(id: SecureRandom.uuid, gym_user_id: @coach.id, sport_document_id: document.id, status: status, file_mime: "image/png", **attrs)

  def documents(*files)
    loaded = ProviderApp::CoachDocumentsContext::Loaded.new(documents: @list, files: files)
    assert_no_trips { ProviderApp::CoachDocumentsDto.new(coaches: [ @coach ], loaded: loaded).for(@coach) }
  end

  test "asked for the documents of the sports they teach; an academy's one sport wins" do
    assert_equal [ "Lifeguard card", "First aid" ], documents.entries.map { _1.document.name_en }
    @academy.sports = %w[martial_arts]
    assert_equal [ "Belt" ], documents.entries.map { _1.document.name_en }
  end

  test "complete and approved, for every status" do
    @coach.sports = %w[swimming]
    card = @list.first
    { [] => [ "missing", false, false ], %w[waiting] => [ "waiting", true, false ], %w[rejected] => [ "rejected", false, false ], %w[approved] => [ "approved", true, true ],
      %w[approved waiting] => [ "waiting", true, true ], %w[approved rejected] => [ "rejected", true, true ] }.each do |statuses, expected|
      mine = documents(*statuses.map { sent(card, _1) })
      assert_equal expected, [ mine.entries.first.status, mine.complete?, mine.approved? ], statuses.inspect
    end
  end

  test "two sports, one document missing: the other sport is approved, and the right document is named" do
    mine = documents(sent(@list[0], "approved"))
    assert mine.approved?("swimming")
    assert_not mine.approved?("football")
    assert_not mine.approved?
    assert_equal [ "First aid" ], mine.waiting_for.map { _1.document.name_en }
  end

  test "a coach whose sports need nothing is complete" do
    @coach.sports = %w[yoga]
    assert documents.complete? && documents.approved?
  end

  test "the answer for the owner's app" do
    file = sent(@list[1], "rejected", rejection_reason: "Blurry", file_mime: "application/pdf")
    @coach.assign_attributes(approval_status: "rejected", approval_reason: "Fix it")
    json = assert_no_trips { ProviderApp::CoachApprovalResponseDto.new(@coach, documents(file)).as_json }
    assert_equal [ "rejected", "Fix it", false ], json.values_at(:status, :reason, :complete)
    assert_equal({ documentId: @list[0].id, sport: "swimming", name: { en: "Lifeguard card", ar: "ع" }, showToClients: true, fileId: nil, status: "missing", reason: nil, isPdf: false, hasApproved: false }, json[:documents].first)
    assert_equal [ file.id, "rejected", "Blurry", true, false ], json[:documents].last.values_at(:fileId, :status, :reason, :isPdf, :hasApproved)
  end
end
