require "test_helper"
require "support/delete_account"

# What the admin sees of an account its owner deleted from the coach app: read only, nothing brings it back.
class Admin::DeletedAccountTest < ActionDispatch::IntegrationTest
  include DeleteAccount

  setup do
    make_place
    with_password(@owner, @sara)
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def delete_account(user) = ProviderApp::DeleteAccountOrchestrator.call(user: user, input: ask_delete)

  test "a coach who deleted their account is named under the coaches" do
    delete_account(@sara)
    get "/admin/providers/#{@provider.id}"
    assert_response :ok
    assert_includes response.body, "Deleted their own account: Sara"
  end

  test "coaches who went with the academy are not said to have deleted their own account" do
    delete_account(@sara)
    travel 1.minute
    delete_account(@owner)
    get "/admin/providers/#{@provider.id}"
    assert_match(/Deleted their own account: (?:Owner[^<]*, )?Sara|Deleted their own account: Sara/, response.body)
    assert_match(/Deleted with the academy: Omar/, response.body)
    assert_no_match(/Deleted their own account:[^<]*Omar/, response.body)
  end

  test "the same phone signing up again after a suspension is pointed out, after a plain delete not" do
    phone = @owner.phone
    @provider.update!(status: "suspended")
    delete_account(@owner)
    old = @provider
    again = Provider.create!(name: "Again", kind: "trainer", status: "pending_review")
    GymUser.create!(provider: again, name: "Again", phone: phone, status: "active", is_owner: true)
    get "/admin/providers/#{again.id}"
    assert_select "[data-closed-before]", /Suspended/
    assert_select "[data-closed-before] a[href=?]", "/admin/providers/#{old.id}"

    make_place
    with_password(@owner)
    phone = @owner.phone
    delete_account(@owner)
    other = Provider.create!(name: "Other", kind: "trainer", status: "pending_review")
    GymUser.create!(provider: other, name: "Other", phone: phone, status: "active", is_owner: true)
    get "/admin/providers/#{other.id}"
    assert_select "[data-closed-before]", false
  end

  test "a deleted academy is labelled, and can't be edited or brought back" do
    delete_account(@owner)
    get "/admin/providers/#{@provider.id}"
    assert_response :ok
    assert_includes response.body, "Deleted by its owner"
    assert_not_includes response.body, "+ Add coach"
    post "/admin/providers/#{@provider.id}/reactivate"
    assert_equal "deleted", @provider.reload.status
  end
end
