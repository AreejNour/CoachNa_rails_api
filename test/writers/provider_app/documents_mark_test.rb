require "test_helper"
require "support/sport_documents"
require "support/documents_mark"

# A3 Task 2: the one Rails entry point to the saved mark (provider_sports.documents_approved).
class ProviderApp::DocumentsMarkTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark

  setup do
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming)
    @omar = @academy.gym_users.create!(name: "Omar", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", coaches: true)
    give_sports(@omar, :swimming)
    sport_file(@omar, swimming("Lifeguard card"), "approved")
    @last = sport_file(@omar, swimming("Swim instructor card"), "waiting")
  end

  def mark = ProviderApp::DocumentsMark

  test "refresh outside a transaction raises" do
    error = assert_raises(ArgumentError) { mark.refresh!(provider_id: @academy.id) }
    assert_match(/inside a transaction/, error.message)
    assert_raises(ArgumentError) { mark.refresh_sport!(sport_id: sport_id("swimming")) }
  end

  test "refresh returns the sports that opened, once" do
    assert_equal [], ActiveRecord::Base.transaction { mark.refresh!(provider_id: @academy.id) }
    @last.update_columns(status: "approved")
    assert_equal [ sport_id("swimming") ], ActiveRecord::Base.transaction { mark.refresh!(provider_id: @academy.id, sport_ids: [ sport_id("swimming") ]) }
    assert_equal [], ActiveRecord::Base.transaction { mark.refresh!(provider_id: @academy.id) }
    assert documents_mark(@academy.id, sport_id("swimming"))
  end

  test "refresh of a sport returns the rows changed" do
    @last.update_columns(status: "approved")
    assert_equal 1, ActiveRecord::Base.transaction { mark.refresh_sport!(sport_id: sport_id("swimming")) }
    assert_equal 0, ActiveRecord::Base.transaction { mark.refresh_sport!(sport_id: sport_id("swimming")) }
  end
end
