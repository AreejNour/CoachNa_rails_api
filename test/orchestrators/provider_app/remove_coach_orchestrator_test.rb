require "test_helper"
require "support/documents_mark"
require "support/delete_account"
require "support/old_remove_coach"
require "support/crowd"

# Removing an academy coach, the new way (the layers) against the old (OldRemoveCoach, SlotGenerator, SessionSport): from the same
# data, the same answer and the same rows saved. A removal makes no new rows, so rows are compared by id.
class ProviderApp::RemoveCoachOrchestratorTest < ActiveSupport::TestCase
  include DeleteAccount

  include DocumentsMark

  setup do
    freeze_time
    make_place
  end

  # Everything a removal can change, as it is now. `updated_at` aside: the old code touched rows it left as they were.
  def saved
    [ GymUser.where(provider_id: @provider.id).map { _1.attributes.except("updated_at") },
      CoachSport.joins(:gym_user).where(gym_users: { provider_id: @provider.id }).map(&:attributes),
      ProviderRefreshToken.joins("JOIN gym_users g ON g.id = provider_refresh_tokens.gym_user_id").where("g.provider_id = ?", @provider.id).map(&:attributes),
      SessionSlot.where(provider_id: @provider.id).map { _1.attributes.except("updated_at") },
      AvailabilityRule.where(provider_id: @provider.id).map { _1.attributes.except("updated_at") },
      ProviderPackage.where(provider_id: @provider.id).map { _1.attributes.except("updated_at") },
      Booking.where(provider_id: @provider.id).map(&:attributes),
      Subscription.where(provider_id: @provider.id).map(&:attributes) ].map { |rows| rows.map(&:to_s).sort }
  end

  def outcome
    answer = begin
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    rescue ApiError => e
      { error: e.status, message: e.message, extra: e.extra }
    end
    { answer: answer, saved: saved }
  end

  def undone
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  def both(coach)
    old = undone { outcome { OldRemoveCoach.remove!(Provider.find(@provider.id), GymUser.find(coach.id)) } }
    new = undone { outcome { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(coach.id)) } }
    [ old, new ]
  end

  # Only what differs, so a failure can be read.
  def assert_same(coach, what = nil)
    old, new = both(coach)
    return pass if old == new

    lines = [ what, ("answer: #{old[:answer]} -> #{new[:answer]}" if old[:answer] != new[:answer]) ].compact
    %w[members coach_sports tokens sessions times packages bookings subscriptions].each_with_index do |part, i|
      next if old[:saved][i] == new[:saved][i]

      lines << "#{part}: only before #{(old[:saved][i] - new[:saved][i]).map { _1[0, 400] }}, only now #{(new[:saved][i] - old[:saved][i]).map { _1[0, 400] }}"
    end
    flunk lines.join("\n")
  end

  test "a coach with every kind of session: own weekly times, moved, handed over, a colleague's date, a cancelled booking, a closed seat" do
    own = weekly_with_sessions(weekday: 1)
    weekly_with_sessions(weekday: 2, kind: "private", at: "09:00", to: "10:00")
    weekly_with_sessions(weekday: 3, published: false)
    sessions = coming(own)
    sessions[0].update!(starts_at: sessions[0].starts_at + 2.hours, ends_at: sessions[0].ends_at + 2.hours, rescheduled_at: Time.current)
    sessions[1].update!(coach_id: @omar.id, coach_changed_at: Time.current)
    book(sessions[2], "cancelled")
    sessions[3].update_columns(booked_count: 1, closed_at: 1.day.ago)
    theirs = weekly_with_sessions(coach: @omar, weekday: 4)
    coming(theirs).first.update!(coach_id: @sara.id, coach_changed_at: Time.current)
    session(nil, at: 5.days.from_now, sport_id: sport_id("swimming"))
    ProviderRefreshToken.create!(gym_user_id: @sara.id, token: "t-#{SecureRandom.hex}", expires_at: 1.day.from_now)
    assert_same(@sara)
  end

  test "the refusals: the owner, booked sessions ahead, a sport still in use" do
    assert_same(@owner, "owner")
    booked = weekly_with_sessions(weekday: 1)
    book(coming(booked).first)
    book(coming(booked).second, "pending_payment")
    assert_same(@sara, "booked")
    SessionSlot.where(rule_id: booked.id).update_all(booked_count: 0)
    Booking.where(slot_id: SessionSlot.where(rule_id: booked.id).select(:id)).update_all(status: "cancelled")
    @owner.sport_ids = [ sport_id("swimming") ]
    @omar.sport_ids = [ sport_id("swimming") ]
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    package(sport: "padel")
    assert_same(@sara, "sport in use")
  end

  test "the sports that follow: the catalog, a coach's weekly times and empty sessions, one sport left" do
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    padel = weekly_with_sessions(weekday: 1, sport_id: sport_id("padel"))
    weekly_with_sessions(coach: @omar, weekday: 2)
    ProviderPackage.create!(provider: @provider, name: "Padel 8", duration_days: 30, price_piastres: 80_000, session_count: 8, sport_id: sport_id("padel"))
    coming(padel).first.update!(coach_id: @omar.id, coach_changed_at: Time.current)
    assert_same(@sara)
  end

  test "an academy with nothing ahead" do
    assert_same(@omar)
  end

  test "the same on random academies" do
    random = Random.new(21)
    12.times do |i|
      make_place
      coaches = [ @owner, @sara, @omar ]
      # Each coach teaches a random mix, so a removal has to pick the first sport left by position, or leave it.
      sports = %w[swimming padel tennis].map { sport_id(_1) }
      [ @sara, @omar ].each { _1.sport_ids = sports.sample(random.rand(1..3), random: random) }
      random.rand(1..5).times do |n|
        rule = weekly_with_sessions(coach: coaches.sample(random: random), weekday: n % 7, kind: %w[group private].sample(random: random),
                                    at: format("%02d:00", 7 + n), to: format("%02d:00", 8 + n), published: random.rand < 0.8,
                                    sport_id: sports.sample(random: random))
        coming(rule).each do |s|
          case random.rand(8)
          when 0 then s.update!(coach_id: coaches.sample(random: random).id, coach_changed_at: Time.current)
          when 1 then s.update!(starts_at: s.starts_at + 1.hour, ends_at: s.ends_at + 1.hour, rescheduled_at: Time.current)
          when 2 then book(s, "cancelled")
          when 3 then s.update_columns(booked_count: 1, closed_at: 1.day.ago)
          end
        end
      end
      random.rand(0..2).times { session(nil, at: random.rand(1..20).days.from_now, coach: [ @sara, @omar ].sample(random: random), sport_id: sports.sample(random: random)) }
      [ @sara, @omar ].each { assert_same(_1, "random #{i}, #{_1.name}") }
    end
  end

  test "the comparison sees a mistake" do
    weekly_with_sessions(weekday: 1)
    session(nil, at: 5.days.from_now, sport_id: sport_id("swimming")) # a one-off: only the step after the weekly times takes it away
    broken = Module.new { def clear_left = nil }
    ProviderApp::CoachRemovalService.prepend(broken)
    old, new = both(@sara)
    assert_not_equal old, new
  ensure
    broken.send(:remove_method, :clear_left)
  end

  test "as many queries for one weekly time as for twelve, and far fewer than before" do
    counts = [ 1, 12 ].map do |n|
      make_place
      n.times { |i| weekly_with_sessions(weekday: i % 7, at: format("%02d:00", 6 + (i / 7)), to: format("%02d:00", 7 + (i / 7))) }
      trips { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id)) }.size
    end
    assert_equal counts.first, counts.last
    make_place
    12.times { |i| weekly_with_sessions(weekday: i % 7, at: format("%02d:00", 6 + (i / 7)), to: format("%02d:00", 7 + (i / 7))) }
    old = undone { trips { OldRemoveCoach.remove!(Provider.find(@provider.id), GymUser.find(@sara.id)) }.size }
    assert_operator counts.last, :<, old
  end

  # The save on its own, with something happening between the read and the save. (Inside one test transaction a change made
  # during the orchestrator's try would be undone with that try, so the save is tested by itself.)
  def plan_now = ProviderApp::CoachRemovalService.new(ProviderApp::RemoveCoachContext.load(provider_id: @provider.id, coach_id: @sara.id, now: Time.current)).plan

  test "a client who books between the read and the save stops the save, and nothing is saved" do
    rule = weekly_with_sessions(weekday: 1)
    plan = plan_now
    book(coming(rule).first)
    assert_raises(ProviderApp::RemoveCoachWriter::Changed) { ProviderApp::RemoveCoachWriter.save!(plan) }
    assert_equal [ "active", coming(rule).size ], [ @sara.reload.status, SessionSlot.where(rule_id: rule.id).upcoming.count ]
  end

  test "a session the hourly job adds between the read and the save stops the save" do
    rule = weekly_with_sessions(weekday: 1)
    plan = plan_now
    session(rule, at: coming(rule).last.starts_at + 7.days, sport_id: rule.sport_id)
    assert_raises(ProviderApp::RemoveCoachWriter::Changed) { ProviderApp::RemoveCoachWriter.save!(plan) }
    assert_equal "active", @sara.reload.status
  end

  test "read again after it stopped, a booked coach is refused as before" do
    rule = weekly_with_sessions(weekday: 1)
    book(coming(rule).first)
    error = assert_raises(ApiError) { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id)) }
    assert_equal [ 409, "coach has booked sessions", 1 ], [ error.status, error.message, error.extra[:count] ]
  end

  def statements_of
    sent = []
    note = ->(*, payload) { sent << payload[:sql].tr("\r\n", "  ") unless payload[:name] == "SCHEMA" || payload[:sql] =~ /\A\s*(SAVEPOINT|RELEASE)/ }
    ActiveSupport::Notifications.subscribed(note, "sql.active_record") { yield }
    sent
  end

  test "it locks the academy before it reads anything, so a sports change at the same moment waits or is seen" do
    weekly_with_sessions(weekday: 1)
    sent = statements_of { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id)) }
    lock = sent.index { _1.include?("FOR NO KEY UPDATE") }
    first_read = sent.index { _1.include?("FROM gym_users m JOIN providers p") }
    assert lock && first_read && lock < first_read, "the academy lock comes first"
  end

  test "it stops the coach's weekly times before its last look, so a session the job is adding is waited for and seen" do
    weekly_with_sessions(weekday: 1)
    sent = statements_of { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id)) }
    times = sent.index { _1.start_with?("UPDATE availability_rules") }
    look = sent.index { _1.include?("rule_id = ANY") }
    assert times && look && times < look, "weekly times first, then the last look"
  end

  test "reads no whole table: not in its reads, not in its save" do
    # Her sport leaves with her, so the save hides packages as well as changing weekly times and sessions.
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    weekly_with_sessions(weekday: 1, sport_id: sport_id("padel"))
    padel = ProviderPackage.create!(provider: @provider, name: "Padel 8", duration_days: 30, price_piastres: 80_000, session_count: 8, sport_id: sport_id("padel"))
    other = Client.create!(phone: phone, password_hash: HASH, full_name: "Crowd")
    Crowd.add(other, Subscription.create!(client: other, partner_type: "training", provider_id: @provider.id, status: "active", price_piastres: 1,
                                          commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 90.days.from_now))
    # Other places' packages and sign-ins too: on a near-empty table Postgres reads it whole whatever its indexes.
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO provider_packages (provider_id, name, duration_days, price_piastres, session_count, booking_type, sport_id, created_at, updated_at)
        SELECT p.id, 'Pack ' || n, 30, 100, 8, 'group', md5('coachna-sport:padel')::uuid, now(), now() FROM providers p, generate_series(1, 2) n WHERE p.name LIKE 'Place %';
      INSERT INTO provider_refresh_tokens (gym_user_id, token, expires_at, created_at)
        SELECT g.id, md5(g.id::text || n), now() + interval '1 day', now() FROM gym_users g, generate_series(1, 2) n
        WHERE g.provider_id IN (SELECT id FROM providers WHERE name LIKE 'Place %');
      ANALYZE provider_packages; ANALYZE provider_refresh_tokens;
    SQL
    scans = full_scans { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id)) }
    assert padel.reload.archived_at, "the package save ran" # nobody teaches padel now: hidden, keeping its sport (owner 2026-12-23)
    assert_empty scans - %w[sports], "read whole: #{scans}" # the 11 sports are read whole on purpose, as in the other contexts
  end

  # A3 Task 3, path 8: removing the only holder closes the sport for everyone else.
  test "removing only holder closes sport" do
    only_holder!(@provider, @sara)
    assert swim_mark(@provider)
    ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@provider.id), coach: GymUser.find(@sara.id))
    assert_equal "removed", @sara.reload.status
    assert_not swim_mark(@provider)
    assert_not takes_clients_sql(@provider.id, @omar.id, sport_id("swimming"))
  end
end
