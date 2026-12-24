require "test_helper"
require "support/session_list"

class ProviderApp::SessionListDtoTest < ActiveSupport::TestCase
  include SessionListData

  setup do
    freeze_time
    make_academy
  end

  # The same session read one association at a time, as session history and one session's page do.
  def one_by_one(id) = ProviderApp::SessionRowDto.call(SessionSlot.find(id), ProviderApp::SessionList.stand_in(@academy))

  test "every session as the other pages show it, without a query" do
    # The owner's own carry the owner's id at an academy (A4).
    plain, cancelled, left = session(coach: @owner), session(coach: @sara, at: 2.days.from_now, status: "cancelled", cancelled_by: @owner.id, cancel_reason: "Rain"), session(coach: @owner, at: 3.days.from_now)
    book(plain)
    leave(book(plain, name: "Layla Hassan"))
    leave(book(cancelled), by: "staff")
    switched = leave(book(left), by: "staff", left_session: { "returned" => false })
    leave(book(left, name: "Mona Adel"), by: "staff", left_session: { "returned" => true })
    book(session(coach: @omar, branch: @zayed, at: 70.days.from_now), switched_from: switched.id)
    loaded = load_list
    shown = assert_no_trips { ProviderApp::SessionListDto.new(loaded).as_json[:sessions] }
    assert_equal [ plain, cancelled, left ].map { one_by_one(_1.id) }, shown
    assert_equal [ "Owner", "Sara" ], shown.first(2).map { _1[:coach][:name] }
    assert_equal [ "Layla" ], shown.first[:clientCancels].map { _1[:clientFirstName] }
    assert_equal [ [ "Zayed", "Omar" ] ], shown.last[:switchedClients].map { _1.values_at(:branchName, :coachName) }
  end

  test "nothing found is an empty list" do
    assert_equal({ sessions: [] }, ProviderApp::SessionListDto.new(load_list).as_json)
  end
end
