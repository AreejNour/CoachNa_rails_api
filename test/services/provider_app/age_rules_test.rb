require "test_helper"

# B: the children's age rule, as coaches_api checks it (src/training/age-rules.ts). Both read the same cases
# (test/fixtures/files/age_rule_cases.json here, src/training/age-rule-cases.json there); the copies must be identical.
class ProviderApp::AgeRulesTest < ActiveSupport::TestCase
  CASES = JSON.parse(Rails.root.join("test/fixtures/files/age_rule_cases.json").read)

  def rules_of(c)
    list = c["rules"] == "example" ? CASES["example"] : c["rules"]
    list.map do |r|
      ProviderApp::AgeRules::Rule.new(sport_id: r["sportId"], min: r["min"], max: r["max"], private_ok: r["private"], group_ok: r["group"], with_adults_ok: r["withAdults"])
    end
  end

  def facts(c)
    s = c["session"]
    { kind: s["kind"], audience: s["audience"], sport_id: s["sportId"], on: Time.iso8601(s["startsAt"]).in_time_zone("Africa/Cairo").to_date,
      other_gender_max_age: c["otherGenderMaxAge"] }
  end

  CASES["cases"].each do |c|
    test "verdict: #{c['name']}" do
      child = ClientChild.new(date_of_birth: Date.iso8601(c["child"]["dob"]), gender: c["child"]["gender"])
      expected = c["expected"]["ok"] ? [ true, nil ] : [ false, c["expected"].except("ok").transform_keys(&:to_sym) ]
      assert_equal expected, ProviderApp::AgeRules.verdict(rules_of(c), child, **facts(c))
    end

    test "sql: #{c['name']}" do
      f = facts(c)
      condition = ProviderApp::AgeRules.sql(rules_of(c), kind: f[:kind], audience: f[:audience], sport_id: f[:sport_id], on_sql: "DATE '#{f[:on].iso8601}'",
                                                         other_gender_max_age: f[:other_gender_max_age])
      row = ActiveRecord::Base.connection.select_value(<<~SQL)
        SELECT #{condition} FROM (VALUES (DATE '#{c['child']['dob']}', '#{c['child']['gender']}')) AS ch(date_of_birth, gender)
      SQL
      assert_equal c["expected"]["ok"], row
    end
  end

  test "the cases are the same file as coaches_api's" do
    node = Rails.root.join("../coaches_api/src/training/age-rule-cases.json")
    skip "coaches_api is not next to this repo" unless node.exist?
    assert_equal node.read, file_fixture("age_rule_cases.json").read
  end

  test "load reads one place's rules" do
    place = Provider.create!(name: "Ages", kind: "academy", status: "approved")
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    ProviderAgeRule.create!(provider: place, min_age: 3, max_age: 5, private_ok: true, group_ok: false, with_adults_ok: false)
    assert_equal [ ProviderApp::AgeRules::Rule.new(sport_id: nil, min: 3, max: 5, private_ok: true, group_ok: false, with_adults_ok: false) ],
                 ProviderApp::AgeRules.load(place.id)
    assert_equal [], ProviderApp::AgeRules.load(other.id)
  end

  test "D2: the place's age for children of the other gender, nil when not set" do
    place = Provider.create!(name: "Ages", kind: "academy", status: "approved")
    assert_nil ProviderApp::AgeRules.other_gender_max_age(place)
    place.update_columns(children_other_gender_max_age: 7)
    assert_equal 7, ProviderApp::AgeRules.other_gender_max_age(place.reload)
  end
end
