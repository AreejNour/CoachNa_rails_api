require "test_helper"

class AdminHelperTest < ActionView::TestCase
  include AdminHelper

  def coach(status) = Coach.new(id: SecureRandom.uuid, status: status)
  def client(status) = Client.new(id: SecureRandom.uuid, status: status)

  test "coach_actions for pending_review" do
    a = coach_actions(coach("pending_review"))
    assert_equal %i[approve request_changes reject edit_details], a.map { |x| x[:key] }
    assert_equal %i[commission reason reason gender_dob], a.map { |x| x[:input] }
  end

  test "coach_actions for approved, suspended, rejected" do
    assert_equal %i[suspend deactivate edit_details], coach_actions(coach("approved")).map { |x| x[:key] }
    assert_equal %i[reactivate deactivate edit_details], coach_actions(coach("suspended")).map { |x| x[:key] }
    assert_equal %i[edit_details], coach_actions(coach("rejected")).map { |x| x[:key] }
    assert_equal %i[edit_details], coach_actions(coach("incomplete")).map { |x| x[:key] }
  end

  test "coach_actions offers a set-password email only for approved or suspended coaches with an email" do
    with_email = Coach.new(id: SecureRandom.uuid, status: "approved", email: "a@example.com")
    item = coach_actions(with_email).find { |x| x[:key] == :send_password_email }
    assert_equal "Send set-password email", item[:label]
    assert_nil item[:input]
    assert_includes coach_actions(Coach.new(id: SecureRandom.uuid, status: "suspended", email: "a@example.com")).map { |x| x[:key] }, :send_password_email
    assert_not_includes coach_actions(coach("approved")).map { |x| x[:key] }, :send_password_email
    assert_not_includes coach_actions(Coach.new(id: SecureRandom.uuid, status: "rejected", email: "a@example.com")).map { |x| x[:key] }, :send_password_email
  end

  test "edit_details carries its label, input and pre-filled values" do
    c = Coach.new(id: SecureRandom.uuid, status: "approved", gender: "male", date_of_birth: Date.new(1990, 3, 12))
    item = coach_actions(c).find { |x| x[:key] == :edit_details }
    assert_equal "Edit gender & date of birth", item[:label]
    assert_equal :gender_dob, item[:input]
    assert_equal({ gender: "male", date_of_birth: "1990-03-12" }, item[:values])
  end

  test "coach deactivate is danger" do
    d = coach_actions(coach("approved")).find { |x| x[:key] == :deactivate }
    assert d[:danger]
    assert_not coach_actions(coach("approved")).first[:danger]
  end

  test "client_actions" do
    a = client_actions(client("active"))
    assert_equal %i[suspend deactivate], a.map { |x| x[:key] }
    assert_equal [ nil, nil ], a.map { |x| x[:input] }
    assert a.last[:confirm].present?
    assert_equal %i[reactivate deactivate], client_actions(client("suspended")).map { |x| x[:key] }
    assert_equal [], client_actions(client("deactivated"))
  end

  test "action_menu partial renders items, dialogs and empty states" do
    c = coach("pending_review")
    html = render(partial: "admin/shared/action_menu",
                  locals: { actions: coach_actions(c), record_id: c.id, return_to: "/admin?x=1", trigger: :button })
    assert_includes html, %(Actions <svg class="i" aria-hidden="true"><use href="#i-chevron-down" /></svg>)
    assert_includes html, %(id="action-#{c.id}-approve")
    assert_includes html, %(name="commission")
    assert_includes html, %(value="/admin?x=1")

    d = coach("approved")
    html = render(partial: "admin/shared/action_menu",
                  locals: { actions: coach_actions(d), record_id: d.id, return_to: "/admin", trigger: :dots })
    assert_includes html, "This cannot be undone."
    assert_includes html, "btn danger"

    empty = coach("rejected")
    html = render(partial: "admin/shared/action_menu",
                  locals: { actions: [], record_id: empty.id, return_to: "/admin", trigger: :button })
    assert_includes html, "No actions for this status"
    assert_equal "", render(partial: "admin/shared/action_menu",
                  locals: { actions: [], record_id: "x", return_to: "/admin", trigger: :dots }).strip
  end
end

class AdminProviderLabelsHelperTest < ActionView::TestCase
  include AdminHelper

  test "provider_document_label for an ID side" do
    assert_equal "ID front", provider_document_label(Document.new(kind: "id_front"))
    assert_equal "ID back", provider_document_label(Document.new(kind: "id_back"))
  end

  test "provider_document_label for a certification with name and issuer" do
    doc = Document.new(kind: "certification", name: "CPR", issuer: "Red Crescent")
    assert_equal "Certification — CPR (Red Crescent)", provider_document_label(doc)
  end

  test "provider_document_label for a bare certification" do
    assert_equal "Certification", provider_document_label(Document.new(kind: "certification"))
    assert_equal "Certification — CPR", provider_document_label(Document.new(kind: "certification", name: "CPR"))
  end

  test "provider_kind_label" do
    assert_equal "Gym", provider_kind_label(Provider.new(kind: "gym"))
    assert_equal "Private coach", provider_kind_label(Provider.new(kind: "trainer"))
    assert_equal "Academy", provider_kind_label(Provider.new(kind: "academy"))
  end
end
