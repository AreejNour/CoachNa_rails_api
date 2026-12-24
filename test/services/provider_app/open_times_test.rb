require "test_helper"

# C: open times, as coaches_api decides them (src/training/open-times.ts). Both read the same cases
# (test/fixtures/files/open_time_cases.json here, src/training/open-time-cases.json there); the copies must be identical.
class ProviderApp::OpenTimesTest < ActiveSupport::TestCase
  CASES = JSON.parse(Rails.root.join("test/fixtures/files/open_time_cases.json").read)
  STARTS_AT = Time.iso8601(CASES["startsAt"])

  def rules_of(c)
    list = c["rules"].nil? ? [] : (c["rules"] == "example" ? CASES["example"] : c["rules"])
    list.map do |r|
      ProviderApp::AgeRules::Rule.new(sport_id: r["sportId"], min: r["min"], max: r["max"], private_ok: r["private"], group_ok: r["group"], with_adults_ok: r["withAdults"])
    end
  end

  def person_of(c)
    p = c["person"]
    child = p["child"] && ClientChild.new(date_of_birth: Date.iso8601(p["child"]["dob"]), gender: p["child"]["gender"])
    ProviderApp::OpenTimes::Person.new(gender: child ? child.gender : p["gender"], child: child, asked: child ? true : p["asked"])
  end

  # Node's answer shape with symbol keys: {ok: true, kind:, audience:} or {ok: false, reason:, ...}.
  def expected(json) = json.transform_keys(&:to_sym)

  CASES["cases"].each do |c|
    test c["name"] do
      ages = ProviderApp::OpenTimes::Ages.new(rules: rules_of(c), other_gender_max_age: c["otherGenderMaxAge"])
      time = ProviderApp::OpenTimes::OpenTime.new(kinds: c["time"]["kinds"], audiences: c["time"]["audiences"], whole_place: c["time"]["wholePlace"],
                                                  starts_at: STARTS_AT, sport_id: CASES["sportId"])
      ask = ProviderApp::OpenTimes::Ask.new(kind: c["ask"]["kind"], as: c["ask"]["as"])
      person = person_of(c)
      decision = ProviderApp::OpenTimes.decide(person, ask, time, ages)
      assert_equal expected(c["decision"]), decision
      next unless c["sessions"]

      sessions = c["sessions"].map do |s|
        ProviderApp::OpenTimes::Slot.new(id: s["id"], place: s["place"], kind: s["kind"], audience: s["audience"], booked_count: s["bookedCount"],
                                         capacity: s["capacity"], starts_at: STARTS_AT, sport_id: CASES["sportId"])
      end
      pick = ProviderApp::OpenTimes.pick_session(sessions, person, ask, decision, ages)
      c["pick"] == "taken" ? assert_nil(pick) : assert_equal({ slot_id: c["pick"]["slotId"], decides: c["pick"]["decides"] }, pick)
    end
  end

  test "the cases are the same file as coaches_api's" do
    node = Rails.root.join("../coaches_api/src/training/open-time-cases.json")
    skip "coaches_api is not next to this repo" unless node.exist?
    assert_equal node.read, file_fixture("open_time_cases.json").read
  end
end
