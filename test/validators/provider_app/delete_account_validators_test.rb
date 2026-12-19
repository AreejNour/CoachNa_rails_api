require "test_helper"
require "support/delete_account"

class ProviderApp::DeleteAccountValidatorsTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
    with_password(@owner, @sara, @omar)
  end

  def check(user, password = PASSWORD, **asked)
    account, input = account_of(user), ask_delete(password, **asked)
    assert_no_trips { ProviderApp::DeleteAccountRulesValidator.call!(account, input) }
  end

  test "the password is needed, 1 to 200 characters of text" do
    [ nil, "", 5, [ "x" ], "x" * 201 ].each do |bad|
      error = assert_raises(ApiError) { ask_delete(bad) }
      assert_equal [ 400, "validation failed", :password ], [ error.status, error.message, error.field ]
    end
    assert_equal "x" * 200, ask_delete("x" * 200).password
  end

  test "an account with nothing ahead may go, without a query" do
    assert_nil check(@owner)
    assert_nil check(@sara)
  end

  test "a wrong password is a 422, so the app stays signed in" do
    assert_refused(422, "wrong_password") { check(@sara, "nope") }
  end

  test "a booked or paying session ahead stops it, and says which" do
    booked = session.tap { book(_1) }
    paying = session(at: 4.days.from_now).tap { book(_1, "pending_payment") }
    session(at: 5.days.from_now)
    error = assert_raises(ApiError) { check(@sara) }
    assert_equal [ 409, "booked sessions ahead", 2 ], [ error.status, error.message, error.extra[:count] ]
    assert_equal [ booked.id, paying.id ], error.extra[:booked].map { _1[:id] }
  end

  test "an owner is stopped by any coach's booked session, a coach only by their own" do
    session(coach: @omar).tap { book(_1) }
    assert_nil check(@sara)
    assert_refused(409, "booked sessions ahead") { check(@owner) }
  end

  test "an owner who saw the booked sessions may go on, with the count they saw" do
    session.tap { book(_1) }
    session(coach: @omar, at: 4.days.from_now).tap { book(_1) }
    assert_nil check(@owner, cancel_booked: 2)
    assert_refused(409, "booked sessions ahead") { check(@owner, cancel_booked: 1) }
    assert_refused(409, "booked sessions ahead") { check(@sara, cancel_booked: 1) }
  end

  test "the count is a whole number" do
    [ -1, 1.5, "2", true ].each { |bad| assert_refused(400, "validation failed") { ask_delete(cancel_booked: bad) } }
  end

  test "the wrong password is told before anything else" do
    session.tap { book(_1) }
    assert_refused(422, "wrong_password") { check(@sara, "nope") }
  end

  test "a gym is refused" do
    make_place(kind: "gym")
    with_password(@owner)
    assert_refused(403, "forbidden") { check(@owner) }
  end

  test "an account already deleted is not found" do
    @sara.update_columns(deleted_at: Time.current)
    assert_refused(404, "not found") { check(@sara) }
  end

  test "a coach may not leave when clients still use a package of a sport only they teach here" do
    @provider.update!(sports: [])
    @owner.update!(sports: %w[football])
    @sara.update!(sports: %w[tennis])
    @omar.update!(sports: %w[football])
    package(sport: "tennis")
    package(sport: "football")
    error = assert_raises(ApiError) { check(@sara) }
    assert_equal [ 409, "sport in use", 1 ], [ error.status, error.message, error.extra[:packages] ]
    assert_nil check(@omar)
  end

  test "a package that was stranded already does not stop anyone" do
    @provider.update!(sports: [])
    @owner.update!(sports: %w[football])
    @sara.update!(sports: %w[football])
    package(sport: "tennis")
    assert_nil check(@sara)
  end
end
