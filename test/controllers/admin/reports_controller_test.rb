require "test_helper"

class Admin::ReportsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Admin", password: "Secret123")
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @coach = GymUser.create!(provider: @academy, name: "Sara Coach", phone: "+201012371009", password_hash: "h", status: "active")
    @nour = Client.create!(phone: "+201088820001", password_hash: "h", full_name: "Nour Ali")
    chat = Conversation.create!(kind: "training", client_id: @nour.id, provider_id: @academy.id)
    @message = Message.create!(conversation_id: chat.id, sender_type: "staff", sender_id: @coach.id, body: "<b>Nasty</b>", sent_at: Time.current)
    @review = TrainingReview.create!(client_id: @nour.id, provider_id: @academy.id, rating: 1, body: "Awful place", status: "visible", tags: [])
  end

  def sign_in = post("/admin/login", params: { email: "team@coachna.app", password: "Secret123" })

  def report(target, type: "message", by: @nour, **more)
    ContentReport.create!(target_type: type, target_id: target.id, reporter_type: by.is_a?(Client) ? "client" : "staff", reporter_id: by.id, provider_id: @academy.id,
                          client_id: @nour.id, reason: "rude", status: "open", created_at: Time.current, **more)
  end

  def queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A(BEGIN|COMMIT|SAVEPOINT|RELEASE)/) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "needs an admin" do
    get admin_reports_path
    assert_redirected_to "/admin/login"
    post admin_decide_report_path(report(@message)), params: { outcome: "hidden" }
    assert_redirected_to "/admin/login"
    assert_nil @message.reload.hidden_at
  end

  test "new reports show what was written, by whom, who reported it and why, with their number in the menu" do
    sign_in
    report(@message, details: "She shouted too")
    report(@review, type: "review", by: @coach)
    get admin_reports_path
    assert_response :ok
    page = response.parsed_body.text.squish
    assert_includes response.body, "&lt;b&gt;Nasty&lt;/b&gt;"
    [ "Sara Coach (Staff of Swim Academy)", "Nour Ali (client)", "She shouted too", "Awful place", "Nour Ali (Client)", "Sara Coach (staff of Swim Academy)" ].each { assert_includes page, _1 }
    assert_select "nav.side a.active .nav-count", text: "2"
  end

  test "hiding a message closes every report of it, and only of it" do
    sign_in
    first, second, other = report(@message), report(@message, by: @coach), report(@review, type: "review", by: @coach)
    post admin_decide_report_path(first), params: { outcome: "hidden" }
    assert_redirected_to admin_reports_path
    assert_not_nil @message.reload.hidden_at
    assert_equal [ %w[closed hidden], %w[closed hidden], [ "open", nil ] ], [ first, second, other ].map { _1.reload.values_at(:status, :outcome) }
    assert_equal @admin.id, first.decided_by

    post admin_decide_report_path(second), params: { outcome: "fine" }
    assert_match(/already/, flash[:alert])
    assert_equal "hidden", second.reload.outcome
    get admin_reports_path(status: "closed")
    assert_includes response.parsed_body.text, "Team Admin"
  end

  test "hiding a review takes it off the public list; closing as fine changes nothing" do
    sign_in
    post admin_decide_report_path(report(@message)), params: { outcome: "fine" }
    assert_nil @message.reload.hidden_at
    post admin_decide_report_path(report(@review, type: "review", by: @coach)), params: { outcome: "hidden" }
    assert_equal "hidden", @review.reload.status
  end

  test "unknown answers and reports" do
    sign_in
    post admin_decide_report_path(report(@message)), params: { outcome: "x" }
    assert_response :bad_request
    post admin_decide_report_path(SecureRandom.uuid), params: { outcome: "fine" }
    assert_response :not_found
    get admin_report_photo_path(SecureRandom.uuid)
    assert_response :not_found
  end

  test "the page takes one query for 1 report and for 50" do
    report(@message)
    one = queries { Admin::ReportsContext.page(status: "open", number: 1) }
    60.times { report(@message, by: Client.create!(phone: format("+2010777%05d", _1), password_hash: "h", full_name: "Client #{_1}")) }
    page = nil
    assert_equal [ 1, 1 ], [ one, queries { page = Admin::ReportsContext.page(status: "open", number: 1) } ]
    assert_equal [ 50, 61 ], [ page.rows.size, page.total ]
  end

  test "a new report is a row of the To decide card: type icon, flagged reason, the words, who and where, and the buttons" do
    sign_in
    report(@message, details: "She shouted too")
    get admin_reports_path
    assert_select ".card-head h2", /To decide/
    assert_select ".card-head", /Hiding asks you to confirm/
    assert_select "article.report", 1
    assert_select "article.report .report-ico svg use[href='#i-chat']"
    assert_select "article.report .pill.danger svg use[href='#i-flag']"
    assert_select "article.report .said", /Nasty/
    assert_equal [ "Written by", "Reported by", "What they said" ], css_select("article.report dl.report-facts dt").map { _1.text.strip }
    assert_select "article.report .report-where svg use[href='#i-home']", 1
    assert_select "article.report .report-do form button.btn.danger svg use[href='#i-eye-off']"
    assert_select "article.report .report-do form button.btn.soft svg use[href='#i-check']"
    assert_select "article.report .report-do form button.btn.soft", /It is fine, close/
    assert_select "article.report .report-do a.btn[href=?] svg use[href='#i-arrow-right']", admin_provider_path(@academy)
  end

  test "a decided report shows the decision, who made it and when, in place of the buttons" do
    sign_in
    post admin_decide_report_path(report(@review, type: "review", by: @coach)), params: { outcome: "fine" }
    get admin_reports_path(status: "closed")
    assert_select ".card-head h2", /Decided/
    assert_select "article.report .report-ico svg use[href='#i-star']"
    assert_select "article.report .report-do form", 0
    assert_select "article.report .report-do .pill.ok svg use[href='#i-check']"
    assert_select "article.report .report-do .pill.ok", /Closed as fine/
    assert_select "article.report .report-do", /Team Admin/
  end
end
