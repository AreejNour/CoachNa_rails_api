require "test_helper"

class Admin::ProviderDecisionTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "provider_decision@example.com", password: "secret123", name: "Admin")
    @provider = Provider.create!(name: "Golden Fitness", status: "pending_review")
    GymUser.create!(provider: @provider, name: "Golden Fitness", phone: "+201099988877",
                    password_hash: "x", is_owner: true)
  end

  test "approve! moves pending_review to approved, sets commission, clears reason, sets reviewed_at" do
    @provider.update!(rejection_reason: "old reason")

    Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "20")

    @provider.reload
    assert_equal "approved", @provider.status
    assert_equal 20.0, @provider.commission_percent.to_f
    assert_nil @provider.rejection_reason
    assert_not_nil @provider.reviewed_at
  end

  # The words are Node's (src/notify/catalog/places.ts, tested there); this is what the request says is missing.
  test "approve! tells a private coach or academy what is still missing, as the notice's facts" do
    @provider.update!(kind: "academy")
    owner = @provider.gym_users.first
    owner.update!(email: "owner@example.com", status: "active")
    branch = Branch.create!(provider: @provider, name: "Main", status: "active")
    sent = lambda do
      @provider.update!(status: "pending_review")
      OutboxMessage.delete_all
      Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "20")
      OutboxMessage.where(kind: "notify").sole.payload
    end

    request = sent.call
    assert_equal [ "place.approved", %w[in_app push email], { "type" => "provider", "id" => owner.id }, { "providerId" => @provider.id } ],
                 request.values_at("type", "channels", "to", "refs")
    assert_equal({ "missing" => %w[package schedule] }, request["facts"])

    ProviderPackage.create!(sport_id: sport_id("padel"), provider: @provider, name: "Eight", duration_days: 30, price_piastres: 10_000, session_count: 8, booking_type: "group")
    assert_equal({ "missing" => %w[schedule] }, sent.call["facts"])

    AvailabilityRule.create!(sport_id: sport_id("padel"), provider: @provider, branch: branch, kind: "group", capacity: 5, weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    assert_equal({}, sent.call["facts"])
  end

  test "approve! creates one ProviderStatusChange with correct fields" do
    assert_difference "ProviderStatusChange.count", 1 do
      Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "15")
    end

    change = ProviderStatusChange.last
    assert_equal "pending_review", change.from_status
    assert_equal "approved", change.to_status
    assert_equal @admin.id, change.admin_id
    assert_equal 15.0, change.commission_percent.to_f
  end

  test "approve! from a non-pending status raises Error and changes nothing" do
    @provider.update!(status: "approved")

    assert_no_difference "ProviderStatusChange.count" do
      assert_raises(Admin::ProviderDecision::Error) do
        Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "20")
      end
    end
  end

  test "approve! with an out-of-range commission raises Error and persists nothing" do
    assert_no_difference "ProviderStatusChange.count" do
      assert_raises(Admin::ProviderDecision::Error) do
        Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "150")
      end
    end
    assert_equal "pending_review", @provider.reload.status
  end

  test "request_changes! and reject! require a non-blank reason" do
    assert_raises(Admin::ProviderDecision::Error) do
      Admin::ProviderDecision.request_changes!(provider: @provider, admin: @admin, reason: "  ")
    end
    assert_raises(Admin::ProviderDecision::Error) do
      Admin::ProviderDecision.reject!(provider: @provider, admin: @admin, reason: "")
    end
  end

  test "suspend only from approved, reactivate only from suspended, deactivate from approved or suspended" do
    @provider.update!(status: "approved")
    Admin::ProviderDecision.suspend!(provider: @provider, admin: @admin, reason: "late payment")
    assert_equal "suspended", @provider.reload.status

    Admin::ProviderDecision.reactivate!(provider: @provider, admin: @admin, reason: "resolved")
    assert_equal "approved", @provider.reload.status

    Admin::ProviderDecision.deactivate!(provider: @provider, admin: @admin, reason: "closed")
    assert_equal "deactivated", @provider.reload.status
  end
end

class Admin::ProviderDecisionDocumentsTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "provider_docs@example.com", password: "secret123", name: "Admin")
    @provider = Provider.create!(name: "Coach Sara", kind: "trainer", status: "pending_review")
  end

  def doc(status, reason = nil)
    Document.create!(provider: @provider, kind: "certification", file_path: "/nowhere",
                     status: status, rejection_reason: reason)
  end

  test "approve! approves every document" do
    pending = doc("pending")
    rejected = doc("rejected", "blurry")

    Admin::ProviderDecision.approve!(provider: @provider, admin: @admin, commission: "20")

    [ pending, rejected ].each do |document|
      document.reload
      assert_equal "approved", document.status
      assert_nil document.rejection_reason
    end
  end

  test "request_changes! leaves documents alone" do
    pending = doc("pending")

    Admin::ProviderDecision.request_changes!(provider: @provider, admin: @admin, reason: "Add a photo")

    assert_equal "pending", pending.reload.status
  end
end
