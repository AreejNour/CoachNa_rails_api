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
    refused "The owner has already activated; their phone can't be changed here.", name: "Other"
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
