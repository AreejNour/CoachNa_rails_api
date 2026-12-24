require "test_helper"
require "support/delete_account"

# The four services that decide what deleting an account changes. None of them uses the database.
class ProviderApp::DeleteAccountServicesTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
  end

  def decide(user)
    account = account_of(user)
    assert_no_trips do
      erase = ProviderApp::AccountService.new(account).erase
      stopped = ProviderApp::WeeklyTimeService.new(account).stop
      clear = ProviderApp::SessionService.new(account).clear_ahead(stopped: stopped)
      packages = ProviderApp::PackageService.new(account).after_delete
      { erase: erase, stopped: stopped, clear: clear, packages: packages }
    end
  end

  test "an owner takes the whole place and everyone in it" do
    plan = decide(@owner)[:erase]
    assert_equal [ @owner.id, @sara.id, @omar.id ].sort, plan.people.map(&:id).sort
    assert_equal @provider.id, plan.place.id
    assert_nil plan.tell_owner
  end

  test "an academy coach goes alone, and the owner is told" do
    plan = decide(@sara)[:erase]
    assert_equal [ @sara.id ], plan.people.map(&:id)
    assert_nil plan.place
    assert_equal [ @owner.id, "Sara" ], [ plan.tell_owner, plan.leaving_name ]
  end

  test "sport documents of everyone who goes, documents with the owner" do
    sport_file(@sara)
    document
    assert_equal @sara.sport_document_files.ids.sort, decide(@sara)[:erase].sport_file_keys.keys.sort
    assert_empty decide(@sara)[:erase].document_paths
    assert_equal 1, decide(@owner)[:erase].document_paths.size
  end

  test "the owner stops every weekly time of the place, a coach only theirs" do
    saras, omars, owners = weekly, weekly(coach: @omar, weekday: 1), weekly(coach: nil, weekday: 2)
    weekly(weekday: 3, published: false)
    assert_equal [ saras.id, omars.id, owners.id ].sort, decide(@owner)[:stopped].map(&:id).sort
    assert_equal [ saras.id ], decide(@sara)[:stopped].map(&:id)
  end

  test "the place closing cancels every empty coming session" do
    a, b = session, session(coach: @omar, at: 4.days.from_now)
    clear = decide(@owner)[:clear]
    assert_equal [ a.id, b.id ].sort, clear.cancel.map(&:id).sort
    assert_empty clear.delete
  end

  test "a coach leaving: never booked goes, booked once is cancelled, a colleague's date is cancelled" do
    own = session(weekly)
    once = session(at: 4.days.from_now).tap { book(_1, "cancelled") }
    Booking.where(slot_id: once.id).update_all(status: "cancelled")
    SessionSlot.where(id: once.id).update_all(booked_count: 0)
    given = session(weekly(coach: @omar, weekday: 1), coach: @sara, at: 5.days.from_now)
    clear = decide(@sara)[:clear]
    assert_equal [ own.id ], clear.delete.map(&:id)
    assert_equal [ once.id, given.id ].sort, clear.cancel.map(&:id).sort
  end

  test "the place closing ends the packages clients still use and flags what they paid" do
    paid, unpaid = package(used: 2), package(paid: nil)
    plan = decide(@owner)[:packages]
    assert_equal [ paid.id, unpaid.id ].sort, plan.packages.map(&:id).sort
    assert_equal [ Payment.find_by(subscription_id: paid.id).id ], plan.payments.map(&:payment_id)
    assert_empty plan.catalog
  end

  test "a coach leaving changes no client's package; a catalog package of a sport nobody teaches any more is hidden" do
    give_sports(@provider)
    give_sports(@owner, "football")
    give_sports(@sara, "tennis")
    give_sports(@omar, "football")
    package(sport: "football")
    @catalog.update!(sport_id: sport_id("tennis"))
    plan = decide(@sara)[:packages]
    assert_empty plan.packages
    assert_equal [ [ @catalog.id, sport_id("tennis") ] ], plan.catalog.map { [ _1.id, _1.sport_id ] }, "hidden, its sport kept"
  end

  test "the catalog stays when the place has sports of its own" do
    package
    assert_empty decide(@sara)[:packages].catalog
  end
end
