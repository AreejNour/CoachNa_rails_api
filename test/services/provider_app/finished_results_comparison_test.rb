require "test_helper"
require "support/old_results"
require "support/old_session_history"

# Results and Session history now count finished sessions, where they counted sessions whose start time had passed. When
# every started session is finished, the answers are the same as before, for fixed and random data; a session not finished
# yet, and only such a session, is left out. Breaking the new code on purpose makes the comparison fail.
class ProviderApp::FinishedResultsComparisonTest < ActiveSupport::TestCase
  HASH = "x".freeze

  setup { freeze_time }

  # An academy of an owner, two coaches and one removed, two branches, and `count` sessions from 60 days ago to 10 days ahead,
  # some cancelled, each with up to four people: booked, a child, a held seat, someone who left; marked or not.
  def make_place(seed, count: 50)
    random = Random.new(seed)
    @academy = Provider.create!(name: "Comparison #{seed}", kind: "academy", status: "approved")
    @branches = %w[Main Zayed].map { Branch.create!(provider: @academy, name: _1, status: "active") }
    @people = [ [ "Owner", true, "active" ], [ "Sara Adel", false, "active" ], [ "Omar Fathy", false, "active" ], [ "Hany Gone", false, "removed" ] ].map.with_index do |(name, owner, status), i|
      GymUser.create!(provider: @academy, name: name, phone: format("+2010124%02d%04d", seed % 100, i), password_hash: HASH, is_owner: owner, status: status)
    end
    clients = Array.new(12) { |i| Client.create!(phone: format("+2010998%02d%03d", seed % 100, i), password_hash: HASH, full_name: %w[Mona Nour Ali Laila][i % 4] + " #{i}") }
    kids = clients.first(4).map { ClientChild.create!(client_id: _1.id, first_name: "Kid", date_of_birth: "2016-01-01", gender: "male") }
    count.times do
      at = Time.current - random.rand(-10.0..60.0).days
      at = at.change(sec: 0) if random.rand < 0.1 # the same start for some, for the pages
      slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branches.sample(random: random), coach_id: [ @people.first.id, *@people.map(&:id) ].sample(random: random), # the owner's own carry the owner's id (A4)
                                 kind: %w[group private].sample(random: random), starts_at: at, ends_at: at + 1.hour, capacity: 10,
                                 status: random.rand < 0.15 ? "cancelled" : "open", rescheduled_at: (at if random.rand < 0.1))
      clients.sample(random.rand(0..4), random: random).each do |client|
        status = random.rand < 0.75 ? "booked" : "cancelled"
        Booking.create!(client: client, child: (kids.find { _1.client_id == client.id } if random.rand < 0.3), slot: slot, provider: @academy,
                        subscription_id: SecureRandom.uuid, status: status, cancelled_by: (%w[client staff].sample(random: random) if status == "cancelled" && random.rand < 0.5),
                        attendance: [ nil, "attended", "missed" ].sample(random: random))
      end
    end
  end

  # Every started session that is open is finished, at its start.
  def finish_every_started = @academy.session_slots.where(status: "open").where("starts_at < ?", Time.current).update_all("finished_at = starts_at, finished_by = 'coach'")

  def result_filters
    from, to = 30.days.ago.iso8601, 2.days.ago.iso8601
    [ {}, { from: from }, { to: to }, { from: from, to: to }, { branch_id: @branches.first.id } ]
  end

  def history_filters
    [ {}, *%w[done moved cancelled].map { { status: _1 } }, { kind: "group" }, { branch_id: @branches.last.id }, { from: 20.days.ago.iso8601, to: 1.day.ago.iso8601 },
      { q: "mona" }, { q: "sara" }, *@people.map { { coach_id: _1.id } } ]
  end

  # Every page of the history, as the app reads it.
  def all_pages(history, filters)
    pages, before = [], nil
    loop do
      page = history.call(provider: @academy, scope: @academy.session_slots, filters: filters.merge(before: before).compact)
      pages << page
      break unless (before = page[:nextBefore])
    end
    pages
  end

  # Every answer of both, by what was asked; the number that differ.
  def answers(results, history)
    [ *result_filters.map { results.overview(@academy, _1) },
      *@people.product(result_filters).map { |member, f| results.coach(@academy, member, f) },
      *history_filters.map { all_pages(history, _1) } ]
  end

  def differences = answers(ProviderApp::OldResults, ProviderApp::OldSessionHistory).zip(answers(ProviderApp::Results, ProviderApp::SessionHistory)).count { _1 != _2 }

  def with_const(owner, name, value)
    was = owner.const_get(name)
    owner.send(:remove_const, name)
    owner.const_set(name, value)
    yield
  ensure
    owner.send(:remove_const, name)
    owner.const_set(name, was)
  end

  test "fixed: the cases at the edges give the same answers" do
    make_place(1, count: 0)
    owner, sara = @people
    book = ->(slot) { Booking.create!(client: Client.create!(phone: "+20109980#{rand(10_000..99_999)}", password_hash: HASH, full_name: "Mona"), slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked") }
    [ 1.second.ago, 1.minute.from_now, 2.days.ago, 40.days.ago ].each do |at|
      [ sara.id, owner.id ].each { |coach| book.(SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branches.first, coach_id: coach, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 4)) }
    end
    book.(SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branches.last, coach_id: sara.id, kind: "private", starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour, capacity: 1, status: "cancelled"))
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branches.last, coach_id: owner.id, kind: "private", starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour, capacity: 1)
    finish_every_started
    assert_equal 0, differences
    assert_equal 6, ProviderApp::Results.overview(@academy, {})[:sessions]
  end

  test "random: every started session finished gives the same answers, for every filter and page" do
    [ 7, 42, 2026 ].each do |seed|
      make_place(seed)
      finish_every_started
      assert_equal 0, differences, "seed #{seed}"
    end
  end

  test "random: a session not finished yet, and only that, is left out" do
    make_place(99, count: 120)
    finish_every_started
    old_history = all_pages(ProviderApp::OldSessionHistory, {}).flat_map { _1[:sessions] }.map { _1[:slotId] }
    old_count = ProviderApp::OldResults.overview(@academy, {})[:sessions]
    waiting = @academy.session_slots.where.not(finished_at: nil).where("starts_at > ?", 3.days.ago)
    held = waiting.where("EXISTS (SELECT 1 FROM bookings WHERE bookings.slot_id = session_slots.id AND bookings.status = 'booked')").count
    ids = waiting.pluck(:id)
    assert_operator held, :>, 0
    waiting.update_all(finished_at: nil, finished_by: nil)
    assert_equal old_history - ids, all_pages(ProviderApp::SessionHistory, {}).flat_map { _1[:sessions] }.map { _1[:slotId] }
    assert_equal old_count - held, ProviderApp::Results.overview(@academy, {})[:sessions]
  end

  test "breaking the new code on purpose is noticed" do
    make_place(5)
    finish_every_started
    assert_equal 0, differences
    # Forgets "with a booked client".
    with_const(ProviderApp::Results, :HELD, "session_slots.status = 'open' AND session_slots.finished_at IS NOT NULL") { assert_operator differences, :>, 0 }
    # Counts the sessions not finished.
    with_const(ProviderApp::Results, :HELD, ProviderApp::Results::HELD.sub("IS NOT NULL", "IS NULL")) { assert_operator differences, :>, 0 }
    # The sessions of the last days are not finished.
    @academy.session_slots.where("starts_at > ?", 10.days.ago).where.not(finished_at: nil).update_all(finished_at: nil)
    assert_operator differences, :>, 0
  end
end
