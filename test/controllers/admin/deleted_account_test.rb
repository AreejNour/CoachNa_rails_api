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
