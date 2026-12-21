require "test_helper"
require "support/delete_account"

class ProviderApp::DeleteAccountValidatorsTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
    with_password(@owner, @sara, @omar)
  end

  def check(user, password = PASSWORD, input: ask_delete(password))
    account = account_of(user)
    plan = ProviderApp::DeletionDateService.new(account).call
    assert_no_trips { ProviderApp::DeleteAccountRulesValidator.call!(account, input, plan) }
  end

  def finish(user) = check(user, input: ProviderApp::DeleteAccountInputValidator::SYSTEM)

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

  test "an owner isn't stopped by booked sessions: the deletion waits for them; a coach is, by their own only" do
    session(coach: @omar).tap { book(_1) }
    assert_nil check(@sara)
    assert_nil check(@owner)
  end

  test "the hourly finish needs no password, and goes only when asked and nothing is left" do
    assert_raises(ProviderApp::DeleteAccountRulesValidator::NotDue) { finish(@owner) }
    @provider.update_columns(deletion_requested_at: Time.current)
    session.tap { book(_1) }
    assert_raises(ProviderApp::DeleteAccountRulesValidator::NotDue) { finish(@owner) }
    SessionSlot.update_all(status: "cancelled")
    assert_nil finish(@owner)
    assert_raises(ProviderApp::DeleteAccountRulesValidator::NotDue) { finish(@sara) }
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
