require "test_helper"
require "support/trips"

class Admin::EditSportOrchestratorTest < ActiveSupport::TestCase
  include Trips

  Invalid = Admin::SportInputValidator::Invalid

  setup { @admin = AdminUser.create!(name: "Team", email: "sports@example.com", password: "secret-pass-1") }

  def padel = Sport.find_by!(key: "padel")
  def version(key = "padel") = Sport.where(key: key).pick(Arel.sql("xmin::text"))
  def form(en: "Padel tennis", ar: "بادل تنس", icon: "target", version: version()) = { name_en: en, name_ar: ar, icon: icon, version: version }
  def edit(key = "padel", **fields) = Admin::EditSportOrchestrator.call(key, form(**fields), admin: @admin)
  # Another admin saves meanwhile: in its own savepoint, so the row gets a new xmin inside the test's transaction.
  def changed_meanwhile = ActiveRecord::Base.transaction(requires_new: true) { Sport.where(key: "padel").update_all(updated_at: Time.current) }

  test "renaming Padel keeps its key and changes its names and icon" do
    assert edit
    sport = padel
    assert_equal [ "padel", "Padel tennis", "بادل تنس", "target" ], [ sport.key, sport.name_en, sport.name_ar, sport.icon ]
    assert_equal @admin.id, sport.updated_by_admin_id
  end

  test "an old version is refused and changes nothing" do
    read = version
    changed_meanwhile
    before = padel.attributes
    assert_equal false, edit(version: read)
    assert_equal before, padel.attributes
  end

  test "a missing version is refused as bad input" do
    assert_equal "Open the sport again and save.", assert_raises(Admin::SportInputValidator::Invalid) { edit(version: nil) }.message
    assert_raises(Admin::SportInputValidator::Invalid) { edit(version: " ") }
    assert_equal "Padel", padel.name_en
  end

  test "a key in the form is ignored" do
    Admin::EditSportOrchestrator.call("padel", form.merge(key: "tennis_2"), admin: @admin)
    assert_equal "padel", padel.key
  end

  test "the names of another sport are refused, ignoring case; its own names in other case are fine" do
    assert_equal "A sport called Tennis already exists.", assert_raises(Invalid) { edit(en: "TENNIS") }.message
    tennis_ar = Sport.find_by!(key: "tennis").name_ar
    assert_raises(Invalid) { edit(ar: tennis_ar) }
    assert edit(en: "PADEL", ar: padel.name_ar)
    assert_equal "PADEL", padel.name_en
  end

  test "bad names and an unknown icon are refused" do
    assert_match(/English and in Arabic/, assert_raises(Invalid) { edit(en: " ") }.message)
    assert_match(/Arabic letters/, assert_raises(Invalid) { edit(ar: "Padel") }.message)
    assert_match(/40 characters/, assert_raises(Invalid) { edit(en: "x" * 41) }.message)
    assert_equal "Choose an icon.", assert_raises(Invalid) { edit(icon: "rocket") }.message
    assert_equal "Padel", padel.name_en
  end

  test "an unknown key is NotFound" do
    assert_raises(Admin::EditSportOrchestrator::NotFound) { edit("chess", version: "1") }
  end

  test "two statements: all sports, then one UPDATE that checks xmin; the thinking layers run none" do
    read = version
    sent = trips { edit(version: read) }
    assert_equal 2, sent.size, sent.join("\n")
    assert_match(/\ASELECT .* FROM "sports"/i, sent.first)
    assert_match(/\AUPDATE "sports" .*xmin::text/i, sent.last)
    input = assert_no_trips { Admin::SportInputValidator.edit!(form(version: "1")) }
    sports = Sport.ordered.to_a
    assert_no_trips { Admin::SportRulesValidator.edit!(sports, sports.find { _1.key == "padel" }, input) }
    assert_no_trips { Admin::SportMapper.edited(input, admin_id: @admin.id, now: Time.current) }
  end
end
