require "test_helper"

# Admin views draw icons from the layout's SVG sprite, never emoji (Tamareeno look, 2026-12-24).
class Admin::NoEmojiTest < ActiveSupport::TestCase
  EMOJI = /[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B50}\u{22EF}\u{25BE}\u{21A9}\u{21AA}\u{FE0F}]/
  SKIP = %r{/admin/(coaches|coach_packages|coach_questions)/|/admin/shared/_payments\.html\.erb\z}

  test "admin views outside nutrition pages contain no emoji" do
    paths = Dir[Rails.root.join("app/views/admin/**/*.erb").to_s].reject { _1.match?(SKIP) }
    assert_operator paths.size, :>, 50
    paths.each { |path| assert_no_match(EMOJI, File.read(path), path.delete_prefix(Rails.root.to_s)) }
  end
end
