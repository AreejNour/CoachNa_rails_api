require "test_helper"

class Admin::ProviderOwnerUpdateTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(name: "Admin", email: "admin_#{SecureRandom.hex(4)}@example.com", password: "password123")
    @provider = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "trainer", name: "Captain Omar", phone: "1001234567", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def update(overrides = {})
    Admin::ProviderOwnerUpdate.call(**{ provider: @provider, name: "Captain Omar", phone: "1001234567", country: "EG" }.merge(overrides))
  end

  def refused(message, overrides)
    error = assert_raises(Admin::ProviderOwnerUpdate::Invalid) { update(overrides) }
    assert_equal message, error.message
  end

  test "updates name and phone of an invited owner" do
    owner = update(name: "Omar Hassan", phone: "1009876543")
    assert_equal "Omar Hassan", owner.reload.name
    assert_equal CoachApp::Input.phone("1009876543", "EG"), owner.phone
  end

  test "refuses once the owner is active" do
    @provider.owner.update!(status: "active")
    refused Admin::ProviderOwnerUpdate::ACTIVATED, name: "Other"
    refused Admin::ProviderOwnerUpdate::ACTIVATED, phone: "1009876543"
  end

  test "an active owner's email can still change, and leaving the email out keeps it" do
    @provider.owner.update!(status: "active", email: "old@example.com")
    owner = Admin::ProviderOwnerUpdate.call(provider: @provider, email: "New@Example.com")
    assert_equal "New@Example.com", owner.reload.email
    assert_equal "Captain Omar", owner.name

    update(name: "Captain Omar", phone: "1001234567")
    assert_equal "New@Example.com", owner.reload.email, "no email given keeps the email"
  end

  test "sets, clears and validates the email" do
    assert_equal "omar@example.com", update(email: "omar@example.com").reload.email
    assert_nil update(email: "").reload.email
    refused "Email is invalid.", email: "not-an-email"
  end

  test "refuses an email another member uses" do
    other = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "trainer", name: "Other", phone: "1002223333", country: "EG", email: "taken@example.com", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "10"
    })
    assert other
    refused "Email already registered.", email: "taken@example.com"
  end

  test "refuses a phone used by a nutrition coach or another current member" do
    taken = CoachApp::Input.phone("1005550000", "EG")
    Coach.create!(full_name: "Nut Coach", phone: taken, password_hash: "h", status: "approved")
    refused "Phone already registered.", phone: "1005550000"
  end

  test "refuses a phone used by another provider's member" do
    other = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "trainer", name: "Other", phone: "1002223333", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "10"
    })
    refused "Phone already registered.", phone: other.owner.phone.sub("+20", "")
  end

  test "keeps the owner's own phone without a duplicate error" do
    assert_equal "Renamed", update(name: "Renamed").reload.name
  end

  test "rejects an invalid name or phone" do
    refused "Name is invalid.", name: ""
    refused "Phone is invalid.", phone: "abc"
  end
end
