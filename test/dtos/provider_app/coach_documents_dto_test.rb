require "test_helper"
require "support/sport_documents"
require "support/trips"

class ProviderApp::CoachDocumentsDtoTest < ActiveSupport::TestCase
  include SportDocuments
  include Trips

  setup do
    @sports = %w[swimming football martial_arts yoga].to_h { [ _1, Sport.new(id: sport_id(_1), key: _1, name_en: _1.humanize, name_ar: "ع", position: 1) ] }
    @coach = GymUser.new(id: SecureRandom.uuid, approval_status: "waiting")
    @taught = %w[swimming football]
    @list = [ doc("Lifeguard card", "swimming", clients: true), doc("First aid", "football"), doc("Belt", "martial_arts") ]
  end

  def doc(name, sport, clients: false) = SportDocument.new(id: SecureRandom.uuid, sport: @sports.fetch(sport), name_en: name, name_ar: "ع", show_to_clients: clients)
  def sent(document, status, **attrs) = SportDocumentFile.new(id: SecureRandom.uuid, gym_user_id: @coach.id, sport_document_id: document.id, status: status, file_mime: "image/png", **attrs)

  def documents(*files)
    loaded = ProviderApp::CoachDocumentsContext::Loaded.new(documents: @list, files: files, taught: { @coach.id => @taught.map { sport_id(_1) } })
    assert_no_trips { ProviderApp::CoachDocumentsDto.new(coaches: [ @coach ], loaded: loaded).for(@coach) }
  end

  test "asked only for the documents of the coach's own sports" do
    assert_equal [ "Lifeguard card", "First aid" ], documents.entries.map { _1.document.name_en }
    @taught = %w[martial_arts]
    assert_equal [ "Belt" ], documents.entries.map { _1.document.name_en }
  end

  test "a coach with no sports of their own is asked for nothing" do
    loaded = ProviderApp::CoachDocumentsContext::Loaded.new(documents: @list, files: [], taught: {})
    assert_empty ProviderApp::CoachDocumentsDto.new(coaches: [ @coach ], loaded: loaded).for(@coach).entries
  end

  test "complete and approved, for every status" do
    @taught = %w[swimming]
    card = @list.first
    { [] => [ "missing", false, false ], %w[waiting] => [ "waiting", true, false ], %w[rejected] => [ "rejected", false, false ], %w[approved] => [ "approved", true, true ],
      %w[approved waiting] => [ "waiting", true, true ], %w[approved rejected] => [ "rejected", true, true ] }.each do |statuses, expected|
      mine = documents(*statuses.map { sent(card, _1) })
      assert_equal expected, [ mine.entries.first.status, mine.complete?, mine.approved? ], statuses.inspect
    end
  end

  test "two sports, one document missing: the other sport is approved, and the right document is named" do
    mine = documents(sent(@list[0], "approved"))
    assert mine.approved?(sport_id("swimming"))
    assert_not mine.approved?(sport_id("football"))
    assert_not mine.approved?
    assert_equal [ "First aid" ], mine.waiting_for.map { _1.document.name_en }
  end

  test "a coach whose sports need nothing is complete" do
    @taught = %w[yoga]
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
