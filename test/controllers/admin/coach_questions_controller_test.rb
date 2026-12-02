require "test_helper"

class Admin::CoachQuestionsControllerTest < ActionDispatch::IntegrationTest
  @@seq = 0

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    @coach = make_coach("Mona Coach")
    @other = make_coach("Other Coach")
  end

  def make_coach(name)
    @@seq += 1
    Coach.create!(full_name: name, phone: format("+20126%07d", @@seq), password_hash: "h", status: "approved")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def ask(coach, label, type: "text", options: nil, required: true)
    CoachApp::Questions.create!(coach, { "type" => type, "label" => label, "required" => required,
                                         "options" => options })
  end

  def base(coach = @coach) = "/admin/coaches/#{coach.id}/questions"
  def tab(coach = @coach) = "/admin/coaches/#{coach.id}?tab=intake"
  def pushes = OutboxMessage.where(kind: "push").order(:created_at)
  def labels = CoachApp::Questions.list(@coach).map(&:label)

  test "requires sign-in" do
    get "#{base}/new"
    assert_redirected_to "/admin/login"
  end

  test "tab lists questions in order with type, required and options" do
    sign_in
    ask(@coach, "Goal?", type: "single_choice", options: [ { "label" => "Lose" }, { "label" => "Gain" } ])
    ask(@coach, "Age", type: "number", required: false)
    ask(@other, "Not Mine")
    get tab
    assert_response :success
    body = response.body
    assert_operator body.index("Goal?"), :<, body.index("Age")
    assert_includes body, "Single choice"
    assert_includes body, "Lose, Gain"
    assert_includes body, "Optional"
    assert_not_includes body, "Not Mine"
  end

  test "first question creates the questionnaire and notifies" do
    sign_in
    assert_difference -> { Questionnaire.count }, 1 do
      post base, params: { question: { type: "text", label: "Injuries?", required: "1" } }
    end
    assert_redirected_to tab
    assert_equal "Question saved.", flash[:notice]
    assert_equal [ "Injuries?" ], labels
    push = pushes.sole
    assert_equal "CoachNa updated your intake questions", push.payload["body"]["en"]
    assert_equal "intake", push.payload["data"]["adminUpdate"]
    assert_equal "coach_home", push.payload["data"]["screen"]
  end

  test "adds every type" do
    sign_in
    (CoachApp::Questions::TYPES - CoachApp::Questions::CHOICE_TYPES).each do |t|
      post base, params: { question: { type: t, label: "Q #{t}", required: "0" } }
      assert_redirected_to tab, t
    end
    CoachApp::Questions::CHOICE_TYPES.each do |t|
      post base, params: { question: { type: t, label: "Q #{t}", required: "1", options: "A\nB\n\nC" } }
      assert_redirected_to tab, t
    end
    list = CoachApp::Questions.list(@coach)
    assert_equal CoachApp::Questions::TYPES.size, list.size
    multi = list.find { |q| q.type == "multi_choice" }
    assert_equal %w[A B C], multi.options.map { |o| o["label"] }
    assert multi.options.all? { |o| o["key"].present? }
    assert_not list.find { |q| q.type == "text" }.required
  end

  test "invalid input re-renders with errors and keeps typed values" do
    sign_in
    [ { type: "text", label: "" }, { type: "bogus", label: "X" },
      { type: "single_choice", label: "X", options: "Only" },
      { type: "single_choice", label: "X", options: "A\nA" },
      { type: "multi_choice", label: "X", options: (1..21).map { |i| "o#{i}" }.join("\n") },
      { type: "text", label: "X", options: "A\nB" } ].each do |bad|
      post base, params: { question: bad }
      assert_response :unprocessable_entity, bad.inspect
      assert_includes response.body, "Check the values"
    end
    post base, params: { question: { type: "single_choice", label: "Typed label", options: "Only" } }
    assert_includes response.body, "Typed label"
    assert_equal 0, pushes.count
    assert_equal [], labels
  end

  test "edit keeps keys for unchanged labels and gives new lines new keys" do
    sign_in
    q = ask(@coach, "Goal?", type: "single_choice", options: [ { "label" => "Lose" }, { "label" => "Gain" } ])
    keys = q.options.to_h { |o| [ o["label"], o["key"] ] }
    get "#{base}/#{q.id}/edit"
    assert_response :success
    patch "#{base}/#{q.id}", params: { question: { type: "text", label: "Goal now?", required: "0",
                                                   options: "Gain\nLose\nMaintain" } }
    assert_redirected_to tab
    q.reload
    assert_equal "Goal now?", q.label
    assert_equal "single_choice", q.type
    assert_not q.required
    by_label = q.options.to_h { |o| [ o["label"], o["key"] ] }
    assert_equal keys["Lose"], by_label["Lose"]
    assert_equal keys["Gain"], by_label["Gain"]
    assert by_label["Maintain"].present?
    assert_not_includes keys.values, by_label["Maintain"]
  end

  test "relabelled option gets a new key and invalid edit leaves question alone" do
    sign_in
    q = ask(@coach, "Goal?", type: "single_choice", options: [ { "label" => "Lose" }, { "label" => "Gain" } ])
    patch "#{base}/#{q.id}", params: { question: { label: "Goal?", options: "Lose" } }
    assert_response :unprocessable_entity
    assert_equal %w[Lose Gain], q.reload.options.map { |o| o["label"] }
  end

  test "relabelled option gets a new key, unchanged keep theirs" do
    sign_in
    q = ask(@coach, "Goal?", type: "single_choice", options: [ { "label" => "Lose" }, { "label" => "Gain" } ])
    keys = q.options.to_h { |o| [ o["label"], o["key"] ] }
    patch "#{base}/#{q.id}", params: { question: { label: "Goal?", options: "Lose\nBuild" } }
    by = q.reload.options.to_h { |o| [ o["label"], o["key"] ] }
    assert_equal keys["Lose"], by["Lose"]
    assert_not_equal keys["Gain"], by["Build"]
  end

  test "edit with duplicate lines is refused and unchanged" do
    sign_in
    q = ask(@coach, "Goal?", type: "single_choice", options: [ { "label" => "Lose" }, { "label" => "Gain" } ])
    patch "#{base}/#{q.id}", params: { question: { label: "New", options: "Lose\nLose" } }
    assert_response :unprocessable_entity
    assert_equal "Goal?", q.reload.label
  end

  test "non-hash question param is a form error, not a 500" do
    sign_in
    post base, params: { question: "abc" }
    assert_response :unprocessable_entity
  end

  test "bad direction shows a move alert" do
    sign_in
    q = ask(@coach, "A")
    post "#{base}/#{q.id}/move", params: { direction: "sideways" }
    assert_redirected_to tab
    assert_equal "Couldn't move that question.", flash[:alert]
    assert_equal 0, pushes.count
  end

  test "type cannot change on edit" do
    sign_in
    q = ask(@coach, "Age", type: "number")
    patch "#{base}/#{q.id}", params: { question: { type: "date", label: "Age2" } }
    assert_equal "number", q.reload.type
  end

  test "archive hides the question" do
    sign_in
    q = ask(@coach, "Gone")
    post "#{base}/#{q.id}/archive"
    assert_redirected_to tab
    assert_equal "Question archived.", flash[:notice]
    assert_equal [], labels
    assert q.reload.is_archived
    assert_equal 1, pushes.count
  end

  test "move up and down swap; ends are no-ops" do
    sign_in
    a = ask(@coach, "A")
    b = ask(@coach, "B")
    c = ask(@coach, "C")
    post "#{base}/#{c.id}/move", params: { direction: "up" }
    assert_equal "Question moved.", flash[:notice]
    assert_equal %w[A C B], labels
    post "#{base}/#{a.id}/move", params: { direction: "down" }
    assert_equal %w[C A B], labels
    follow_redirect! # show (and so clear) the earlier "moved" flash
    pushes.delete_all
    post "#{base}/#{c.id}/move", params: { direction: "up" }
    assert_response :redirect
    follow_redirect!
    assert_not_includes response.body, "Question moved."
    assert_equal %w[C A B], labels
    post "#{base}/#{b.id}/move", params: { direction: "down" }
    assert_response :redirect
    follow_redirect!
    assert_not_includes response.body, "Question moved."
    assert_equal %w[C A B], labels
    assert_equal 0, pushes.count
  end

  test "move skips archived neighbours" do
    sign_in
    a = ask(@coach, "A")
    b = ask(@coach, "B")
    c = ask(@coach, "C")
    CoachApp::Questions.archive!(@coach, b.id)
    post "#{base}/#{c.id}/move", params: { direction: "up" }
    assert_equal %w[C A], labels
    assert_equal a.id, CoachApp::Questions.list(@coach).last.id
  end

  test "another coach's question is refused" do
    sign_in
    foreign = ask(@other, "Theirs")
    get "#{base}/#{foreign.id}/edit"
    assert_redirected_to tab
    assert_equal "Question not found.", flash[:alert]
    patch "#{base}/#{foreign.id}", params: { question: { label: "Hacked" } }
    assert_equal "Question not found.", flash[:alert]
    post "#{base}/#{foreign.id}/archive"
    post "#{base}/#{foreign.id}/move", params: { direction: "up" }
    assert_equal "Question not found.", flash[:alert]
    assert_equal "Theirs", foreign.reload.label
    assert_not foreign.is_archived
    assert_equal 0, pushes.count
  end

  test "edits in a row send one push" do
    sign_in
    q = ask(@coach, "A")
    3.times { |i| patch "#{base}/#{q.id}", params: { question: { label: "L#{i}" } } }
    assert_equal 1, pushes.count
  end

  test "services move! rejects a bad direction" do
    q = ask(@coach, "A")
    assert_raises(ApiError) { CoachApp::Questions.move!(@coach, q.id, "sideways") }
  end
end
