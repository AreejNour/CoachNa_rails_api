require "test_helper"
require "support/notify_compare"

# TEMPORARY (Task 15). Proves the Rails comparison plumbing end to end, Windows shell-out included, on a test-only
# Node catalog entry (`test.cmp_dummy`, coaches_api/src/notify/compare/fixtures/dummy.ts), not a real notification:
# CoachApp::Outbox.push! (the old way) against a `notify` row with the same text. One changed letter must then give
# exactly one difference. Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class NotifyCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  def make_client(languages)
    conn = ActiveRecord::Base.connection
    id = SecureRandom.uuid
    phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"
    conn.execute(ActiveRecord::Base.sanitize_sql_array([
      "insert into clients (id, phone, password_hash, full_name, email) values (?, ?, 'x', 'Mona Ali', ?)",
      id, phone, "#{id}@example.com"
    ]))
    languages.each do |language|
      conn.execute(ActiveRecord::Base.sanitize_sql_array([
        "insert into device_tokens (owner_type, owner_id, token, platform, language) values ('client', ?, ?, 'android', ?)",
        id, "ExponentPushToken[cmp-#{SecureRandom.uuid}]", language
      ]))
    end
    id
  end

  def old_way(client_id)
    CoachApp::Outbox.push!(
      payload: { recipient: { type: "client", id: client_id }, title: { ar: "تقييم جديد", en: "New review" },
                 body: { ar: "Mona قيمتك", en: "Mona rated you" }, data: { screen: "reviews" } },
      type: "new_review"
    )
  end

  def new_way(client_id, type)
    OutboxMessage.create!(kind: "notify", payload: {
      v: 1, type: type, to: { type: "client", id: client_id }, channels: %w[in_app push], refs: {}, facts: { who: "Mona" }
    })
  end

  test "the old and the new way of the same text give no difference" do
    lines = NotifyCompare.case!("rails_dummy", setup: -> { make_client(%w[ar en]) }, ordered_in_app: true, fixtures: %w[dummy],
                                                expect: { inApp: 1, push: 2 }) do |mode, client_id|
      mode == :old ? old_way(client_id) : new_way(client_id, "test.cmp_dummy")
    end
    assert_equal [], lines
  end

  test "one changed letter gives exactly one difference (the mistake check)" do
    lines = NotifyCompare.run("rails_dummy_typo", setup: -> { make_client(%w[ar]) }, ordered_in_app: true, fixtures: %w[dummy]) do |mode, client_id|
      mode == :old ? old_way(client_id) : new_way(client_id, "test.cmp_dummy_typo")
    end
    assert_equal [ 'inApp bodyEn: "Mona rated you" → "Mona rated yuu"' ], lines
  end

  test "two empty runs fail: nothing delivered is no proof" do
    error = assert_raises(RuntimeError) { NotifyCompare.case!("rails_empty") { |_mode, _ctx| nil } }
    assert_match "the old run delivered nothing in any channel", error.message
  end
end
