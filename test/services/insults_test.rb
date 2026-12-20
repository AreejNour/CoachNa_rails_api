require "test_helper"

# The same cases as coaches_api src/moderation/insults.test.ts.
class InsultsTest < ActiveSupport::TestCase
  test "clear insults, however they are written" do
    [ "you are a BITCH", "fuuuuck off", "fuck!", "انت شرموطه", "شــرمــوطة", "يا ابنَ الكَلب", "والشرموطة", "اسكت يا كلب." ].each { |text| assert Insults.in?(text), text }
  end

  test "words that can be innocent" do
    [ nil, "", "See you on Sunday at 5", "My dog is ill", "كلبي مريض اليوم", "المياه وسخة اليوم", "حمام السباحة نظيف", "Scunthorpe", "class pass assistant", "الحصة يوم الأحد" ].each { |text| assert_not Insults.in?(text), text.inspect }
  end

  test "the list is the Node API's" do
    node = Rails.root.join("../coaches_api/src/moderation/insults.ts")
    skip "coaches_api is not beside this project" unless node.exist?

    list = node.read[/INSULTS = \[(.*?)\]/m, 1].scan(/'([^']+)'/).flatten
    assert_equal list, YAML.load_file(Rails.root.join("config/insults.yml"))
  end
end
