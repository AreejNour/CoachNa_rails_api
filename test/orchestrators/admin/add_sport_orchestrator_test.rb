require "test_helper"
require "support/trips"

class Admin::AddSportOrchestratorTest < ActiveSupport::TestCase
  include Trips

  Invalid = Admin::SportInputValidator::Invalid

  setup { @admin = AdminUser.create!(name: "Team", email: "sports@example.com", password: "secret-pass-1") }

  def doc(en, ar = "ع #{en}", from: [ "academy_coach" ], clients: nil)
    { name_en: en, name_ar: ar, from: from, show_to_clients: clients }.compact
  end

  def form(en = "Squash", ar = "الإسكواش", icon: "target", documents: [])
    { name_en: en, name_ar: ar, icon: icon, documents: documents.each_with_index.to_h { |row, i| [ i.to_s, row ] } }
  end

  def add(...) = Admin::AddSportOrchestrator.call(form(...), admin: @admin)

  test "adds a hidden sport last, with its documents" do
    sport = add(documents: [ doc("Squash licence", clients: "1") ])
    sport = Sport.find(sport.id)
    assert_equal "squash", sport.key
    assert_equal [ "Squash", "الإسكواش", "target" ], [ sport.name_en, sport.name_ar, sport.icon ]
    assert_equal 12, sport.position
    assert_not sport.shown
    assert_equal @admin.id, sport.updated_by_admin_id
    documents = SportDocument.active.where(sport_id: sport.id).to_a
    assert_equal 1, documents.size
    assert_equal [ "Squash licence", "ع Squash licence", true, true ],
                 documents.first.attributes.values_at("name_en", "name_ar", "from_academy_coach", "show_to_clients")
    assert_equal "squash", Sport.ordered.last.key
  end

  test "the key is made from the English name" do
    assert_equal "table_tennis", add("  Table tennis!! ", "تنس الطاولة").key
    assert_equal "table_tennis", Admin::SportInputValidator.key("Table tennis")
    assert_nil Admin::SportInputValidator.key("!!")
    assert_nil Admin::SportInputValidator.key("9 ball")
  end

  test "accented letters lose their accents in the key" do
    assert_equal "petanque", Admin::SportInputValidator.key("Pétanque")
    assert_equal "petanque", add("Pétanque", "البيتانك").key
  end

  test "a key too short or not starting with an English letter gets its own message" do
    assert_equal "Make the English name at least 2 letters long.", assert_raises(Invalid) { add("A", "أ") }.message
    not_latin = "Start the English name with an English letter, for example Table tennis."
    assert_equal not_latin, assert_raises(Invalid) { add("سباحة", "سباحة") }.message
    assert_equal not_latin, assert_raises(Invalid) { add("9 ball", "بلياردو") }.message
    assert_equal 11, Sport.count
  end

  test "a name whose key is taken is refused and nothing is saved" do
    assert_no_difference -> { Sport.count } do
      assert_no_difference -> { SportDocument.count } do
        error = assert_raises(Invalid) { add("Padel!", "البادل الجديد", documents: [ doc("Card") ]) }
        assert_equal "A sport called Padel already exists.", error.message
      end
    end
  end

  test "an English or Arabic name already used, ignoring case, is refused" do
    assert_equal "Another sport (Swimming) already uses this Arabic name.", assert_raises(Invalid) { add("Pool", "السباحة") }.message
    assert_equal "A sport called Yoga already exists.", assert_raises(Invalid) { add("YOGA", "يوجا جديدة") }.message
  end

  test "an Arabic name without Arabic letters is refused" do
    assert_no_difference -> { Sport.count } do
      error = assert_raises(Invalid) { add("Squash", "Squash") }
      assert_match(/Arabic/, error.message)
    end
  end

  test "bad names, icons and document rows are refused" do
    assert_raises(Invalid) { add("", "الإسكواش") }
    assert_raises(Invalid) { add("S" * 41, "الإسكواش") }
    assert_raises(Invalid) { add("Squash", "ال" * 21) }
    assert_raises(Invalid) { add("Squash", icon: "rocket") }
    assert_raises(Invalid) { add("!!", "الإسكواش") }
    assert_match(/Arabic/, assert_raises(Invalid) { add(documents: [ doc("Card"), doc("Licence", "") ]) }.message)
    assert_match(/who sends/i, assert_raises(Invalid) { add(documents: [ doc("Card", from: []) ]) }.message)
    assert_match(/same name/, assert_raises(Invalid) { add(documents: [ doc("Card", "أ"), doc("card", "ب") ]) }.message)
    assert_equal 11, Sport.count
  end

  test "the validators and the mapper run no query" do
    sports = Sport.ordered.to_a
    input = assert_no_trips { Admin::SportInputValidator.call!(form(documents: [ doc("Card") ])) }
    assert_no_trips { Admin::SportRulesValidator.call!(sports, input) }
    rows = assert_no_trips { Admin::SportMapper.new_rows(input, admin_id: @admin.id, now: Time.current) }
    assert_equal false, rows[:sport][:shown]
    assert_not rows[:sport].key?(:position)
    assert_equal rows[:sport][:id], rows[:documents].first[:sport_id]
  end

  test "saving sends the same number of queries with 1 document as with 5" do
    one = trips { add(documents: [ doc("Card") ]) }
    five = trips { add("Rowing", "التجديف", documents: Array.new(5) { doc("Card #{_1}") }) }
    assert_equal one.size, five.size
    assert_operator one.size, :<=, 5
    assert_equal 5, SportDocument.where(sport_id: Sport.find_by!(key: "rowing").id).count
  end

  test "two sports on the same position are ordered by name" do
    Sport.where(key: "yoga").update_all(position: 10)
    keys = Sport.ordered.pluck(:key)
    assert_equal %w[athletics yoga], keys.last(2)
  end
end
