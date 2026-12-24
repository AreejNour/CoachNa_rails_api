require "test_helper"
require "support/sport_documents"
require "support/documents_mark"
require "support/trips"

# A3 Task 7: per sport, whether the academy's set is uploaded and approved, so the coach app never works the rule out itself.
class ProviderApp::CoachApprovalResponseDtoTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark
  include Trips

  setup do
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :tennis)
    @owner = member("Nour", is_owner: true, coaches: false)
    @sara = member("Sara", sports: %w[swimming])
    @omar = member("Omar", sports: %w[swimming])
  end

  def member(name, sports: [], **attrs)
    @academy.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", coaches: true, **attrs)
            .tap { give_sports(_1, *sports) if sports.any? }
  end

  def set_of(coach, sport = "swimming")
    json = ProviderApp::CoachApprovalResponseDto.new(coach, ProviderApp::CoachDocumentsDto.load([ coach ]).for(coach)).as_json
    json[:academySets].find { _1[:sport] == sport }&.except(:sport)
  end

  test "nothing uploaded" do
    assert_equal({ uploaded: false, approved: false, holderId: nil }, set_of(@sara))
  end

  test "another coach's waiting set is uploaded, not approved" do
    swim_set!(@omar, "waiting")
    assert_equal({ uploaded: true, approved: false, holderId: @omar.id }, set_of(@sara))
  end

  test "approved follows the saved mark, whatever the files" do
    ProviderSport.where(provider_id: @academy.id).update_all(documents_approved: true)
    assert_equal({ uploaded: false, approved: true, holderId: nil }, set_of(@sara))
  end

  test "a split set is not uploaded; only rejected files are not uploaded" do
    sport_file(@sara, swimming("Lifeguard card"), "approved")
    sport_file(@omar, swimming("Swim instructor card"), "waiting")
    assert_equal false, set_of(@sara)[:uploaded]
    sport_file(@sara, swimming("Swim instructor card"), "rejected")
    assert_equal false, set_of(@sara)[:uploaded]
  end

  test "hidden: Omar's full set ignored, the owner's counted" do
    swim_set!(@omar)
    @academy.update_columns(show_coaches: false)
    assert_equal({ uploaded: false, holderId: nil }, set_of(@sara).slice(:uploaded, :holderId))
    swim_set!(@owner, "waiting")
    assert_equal({ uploaded: true, holderId: @owner.id }, set_of(@sara).slice(:uploaded, :holderId))
  end

  test "the owner not coaching sees the sets of every sport the academy offers that has documents" do
    assert_equal [ "Lifeguard card", "Swim instructor card" ], ProviderApp::CoachDocumentsDto.load([ @owner ]).for(@owner).entries.map { _1.document.name_en }
    assert set_of(@owner)
  end

  test "the context's query count is unchanged" do
    assert_equal 3, trips { ProviderApp::CoachDocumentsContext.load(coaches: [ @sara, @omar ]) }.size
  end
end
