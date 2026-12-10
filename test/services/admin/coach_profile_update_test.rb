require "test_helper"

class Admin::CoachProfileUpdateTest < ActiveSupport::TestCase
  setup do
    @coach = Coach.create!(full_name: "Mona Coach", phone: "+201001234567", email: "mona@example.com", password_hash: "h",
                           status: "approved", bio: "Old bio", years_experience: 3, specialties: [ "weight_loss" ])
  end

  def params(overrides = {})
    { full_name: "Mona Ali", phone: "1001234567", country: "EG", email: "mona@example.com", bio: "New bio",
      years_experience: "6", specialties: [ "weight_loss" ] }.merge(overrides)
  end

  def update(overrides = {}) = Admin::CoachProfileUpdate.call(coach: @coach, params: params(overrides))

  def refused(overrides)
    assert_raises(Admin::CoachProfileUpdate::Invalid) { update(overrides) }.errors
  end

  test "saves the profile fields" do
    update(phone: "1009998888", email: "new@example.com")
    @coach.reload
    assert_equal [ "Mona Ali", "+201009998888", "new@example.com", "New bio", 6 ],
                 [ @coach.full_name, @coach.phone, @coach.email, @coach.bio, @coach.years_experience ]
  end

  test "keeps one phone = one type and unique emails" do
    Coach.create!(full_name: "Other", phone: "+201005550000", email: "other@example.com", password_hash: "h")
    provider = Provider.create!(name: "Captain", kind: "trainer", status: "approved")
    GymUser.create!(provider: provider, name: "Captain", phone: "+201006660000", password_hash: "h", is_owner: true)

    assert_includes refused(phone: "1005550000"), "Phone already registered."
    assert_includes refused(phone: "1006660000"), "Phone already registered."
    assert_includes refused(email: "other@example.com"), "Email already registered."
  end

  test "checks every field" do
    errors = refused(full_name: "", phone: "abc", email: "x", bio: "", years_experience: "-1", specialties: [])
    assert_equal 6, errors.size
  end

  test "an incomplete, rejected or deactivated coach can't be edited" do
    %w[incomplete rejected deactivated].each do |status|
      @coach.update!(status: status)
      assert_raises(Admin::CoachProfileUpdate::Invalid) { update }
    end
  end
end
