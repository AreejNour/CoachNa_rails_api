require "test_helper"

class Admin::ProviderEditingTest < ActiveSupport::TestCase
  def provider(kind:, status:)
    Provider.create!(name: "#{kind} #{status}", kind: kind, status: status)
  end

  test "editable? is true for trainer and academy in incomplete, pending_review, approved, suspended" do
    %w[trainer academy].each do |kind|
      %w[incomplete pending_review approved suspended].each do |status|
        assert Admin::ProviderEditing.editable?(provider(kind: kind, status: status)),
               "expected #{kind}/#{status} to be editable"
      end
    end
  end

  test "editable? is false for rejected and deactivated" do
    %w[trainer academy].each do |kind|
      %w[rejected deactivated].each do |status|
        assert_not Admin::ProviderEditing.editable?(provider(kind: kind, status: status)),
                   "expected #{kind}/#{status} not to be editable"
      end
    end
  end

  test "editable? is false for a gym even when approved" do
    assert_not Admin::ProviderEditing.editable?(provider(kind: "gym", status: "approved"))
  end

  test "check! returns nil when editable" do
    assert_nil Admin::ProviderEditing.check!(provider(kind: "trainer", status: "approved"))
  end

  test "check! raises the gym message for a gym" do
    error = assert_raises(Admin::ProviderEditing::Error) do
      Admin::ProviderEditing.check!(provider(kind: "gym", status: "approved"))
    end
    assert_equal "Only private coaches and academies can be edited here.", error.message
  end

  test "check! raises the status message with the lowercase label for a blocked private coach" do
    error = assert_raises(Admin::ProviderEditing::Error) do
      Admin::ProviderEditing.check!(provider(kind: "trainer", status: "rejected"))
    end
    assert_equal "This private coach is rejected and can't be edited.", error.message
  end

  test "check! raises the status message with the label for a deactivated academy" do
    error = assert_raises(Admin::ProviderEditing::Error) do
      Admin::ProviderEditing.check!(provider(kind: "academy", status: "deactivated"))
    end
    assert_equal "This academy is deactivated and can't be edited.", error.message
  end
end
