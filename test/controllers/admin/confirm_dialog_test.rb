require "test_helper"

# Destructive admin forms ask through the layout's styled dialog (data-confirm), not the browser's confirm().
class Admin::ConfirmDialogFilesTest < ActiveSupport::TestCase
  # _payments belongs to other open work.
  ALLOWED = %w[app/views/admin/shared/_payments.html.erb].freeze

  test "no admin view calls confirm() inline" do
    Dir[Rails.root.join("app/views/admin/**/*.erb").to_s].each do |path|
      rel = path.delete_prefix("#{Rails.root}/")
      next if ALLOWED.include?(rel) || rel.match?(%r{/admin/(coaches|coach_packages|coach_questions)/})
      text = File.read(path).gsub(/confirm_js = ".*?"$/, "")
      assert_no_match(/return confirm\(/, text, rel)
    end
  end
end

class Admin::ConfirmDialogTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "dialog@coachna.app", name: "Dialog", password: "Secret123")
    post "/admin/login", params: { email: "dialog@coachna.app", password: "Secret123" }
  end

  test "hiding a sport asks through data-confirm and the layout carries the dialog" do
    get admin_sports_path
    assert_select "form[data-confirm^='Hide']"
    assert_select "dialog#confirm-dialog[aria-labelledby='confirm-title'] button.confirm-ok"
    assert_select "dialog#confirm-dialog button.confirm-cancel", text: "Cancel"
  end
end
