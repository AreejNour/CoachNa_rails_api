require "test_helper"

class CoachApp::PlanFingerprintTest < ActiveSupport::TestCase
  def component(over = {})
    { kind: "food", food_id: "f1", quantity: "150.00", unit: "g", preparation: nil, macro: nil,
      macro_grams: nil, portion_group: nil, portion_count: nil, free_text: nil, import_flag: nil }.merge(over)
  end

  def options(comp: {}, title: "Lunch", meal_notes: nil, option_notes: nil, label: "Day 1")
    [ { label: label, notes: option_notes,
        meals: [ { slot: "lunch", position: 1, title: title, notes: meal_notes,
                   components: [ component(comp) ] } ] } ]
  end

  def fp(*args, **kw) = CoachApp::PlanFingerprint.call(options(*args, **kw))

  test "the same options give the same digest" do
    assert_equal fp, fp
    assert_match(/\A\h{64}\z/, fp)
  end

  test "a changed quantity, food, meal title or label changes it" do
    assert_not_equal fp, fp(comp: { quantity: "200.00" })
    assert_not_equal fp, fp(comp: { food_id: "f2" })
    assert_not_equal fp, fp(title: "Dinner")
    assert_not_equal fp, fp(label: "Day 2")
  end

  test "notes and import flags do not change it" do
    assert_equal fp, fp(meal_notes: "n", option_notes: "o")
    assert_equal fp, fp(comp: { import_flag: "check this" })
  end
end
