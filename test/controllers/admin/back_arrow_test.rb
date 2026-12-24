require "test_helper"

# Owner, 2026-12-24: a back button is a plain back arrow (←), not a chevron with "Back to …" words.
class Admin::BackArrowTest < ActiveSupport::TestCase
  VIEWS = Dir[Rails.root.join("app/views/admin/**/*.html.erb")]

  test "no admin page draws a back button with the chevron icon or Back-to words" do
    offenders = VIEWS.select { File.read(_1).match?(/name: "back"|> Back to /) }
    assert_empty offenders.map { _1.delete_prefix("#{Rails.root}/") }
  end

  test "the shared back button is a plain arrow with a label for screen readers" do
    html = Admin::BaseController.render(partial: "admin/shared/back", locals: { path: "/admin/providers", label: "Back to sessions" })
    frag = Nokogiri::HTML5.fragment(html)
    link = frag.at_css("a.back-arrow[href='/admin/providers'][aria-label='Back to sessions']")
    assert link, html
    assert link.at_css("use[href='#i-arrow-left']")
    assert_equal "", link.text.strip
  end

  # Owner, 2026-12-24: the top of a page is the back arrow and the links on one line: "← Providers › Place › Session".
  OUT_OF_SCOPE = %r{admin/(coaches|coach_packages|coach_questions|chats|reviews|subscriptions)/}
  test "every breadcrumb in scope sits on one line with the back arrow before it" do
    offenders = VIEWS.reject { _1.match?(OUT_OF_SCOPE) }.select do |f|
      text = File.read(f)
      text.include?('class="crumbs"') && !text.match?(/<div class="page-back"><%= render "admin\/shared\/back"[^\n]*%>\s*<div class="crumbs">/)
    end
    assert_empty offenders.map { _1.delete_prefix("#{Rails.root}/") }
    with_arrow = VIEWS.reject { _1.match?(OUT_OF_SCOPE) }.select { File.read(_1).include?('<div class="page-back">') }
    assert_equal with_arrow.size, with_arrow.count { File.read(_1).include?('class="crumbs"') }, "an arrow without its links"
  end
end
