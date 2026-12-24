require "test_helper"
require "support/trips"
require "support/crowd"
require "support/old_place_audience"

# Changing who a place is for, the new way (the layers) against the old (OldPlaceAudience, SlotGenerator): from the same
# data, the same place, weekly times and sessions saved. Sessions are compared by what they are, not by id: both ways make some
# again.
class ProviderApp::ChangePlaceAudienceOrchestratorTest < ActiveSupport::TestCase
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  ALL = Provider::AUDIENCES
  LISTS = (1..ALL.size).flat_map { ALL.combination(_1).to_a }.freeze # every list a place can choose, all four included
  SESSION_FACTS = %w[rule_id starts_at ends_at status audience closed_at capacity booked_count coach_id branch_id kind sport_id
                     rule_starts_at cancelled_at rescheduled_at coach_changed_at].freeze

  setup do
    freeze_time
    @seq = 0
  end

  def place(audiences: ALL)
    provider = Provider.create!(name: "Place #{@seq += 1}", kind: "academy", status: "approved", audiences: audiences)
    [ provider, Branch.create!(provider: provider, name: "Main", status: "active") ]
  end

  def coach(provider) = GymUser.create!(provider: provider, name: "Coach #{@seq += 1}", phone: format("+20100555%04d", @seq), password_hash: HASH, status: "active")

  def rule(provider, branch, **attrs)
    AvailabilityRule.create!({ sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00",
                               published: true, audience: "mixed" }.merge(attrs)).tap { ProviderApp::SlotGenerator.materialize_rule(_1) }
  end

  def session(provider, branch, at:, **attrs)
    SessionSlot.create!({ sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 1, booked_count: 0,
                          status: "open", audience: "mixed" }.merge(attrs))
  end

  def book(slot, status: "booked", seat: true)
    client = Client.create!(phone: format("+20100444%04d", @seq += 1), password_hash: HASH, full_name: "Client #{@seq}", status: "active")
    sub = Subscription.create!(client_id: client.id, partner_type: "training", provider_id: slot.provider_id, status: "active", price_piastres: 100,
                               commission_percent: 10, commission_piastres: 10, starts_at: 1.day.ago, ends_at: 60.days.from_now, sessions_total: 8)
    Booking.create!(client: client, slot: slot, provider_id: slot.provider_id, subscription_id: sub.id, party_size: 1, status: status)
    slot.update_columns(booked_count: slot.booked_count + 1) if seat
  end

  # Everything a change of types can touch, by what it is.
  def snapshot(provider)
    place = Provider.find(provider.id).slice("audiences", "audience")
    times = AvailabilityRule.where(provider_id: provider.id).order(:id).map { _1.slice("id", "audience", "published") }
    sessions = SessionSlot.where(provider_id: provider.id).map { |s| SESSION_FACTS.map { s[_1] } }.sort_by(&:to_s)
    { place: place, times: times, sessions: sessions }
  end

  # The same change both ways, each undone afterwards: what each saved.
  def both(provider, list)
    old = undone { OldPlaceAudience.set!(Provider.find(provider.id), list); snapshot(provider) }
    new = undone { ProviderApp::ChangePlaceAudienceOrchestrator.call(provider: Provider.find(provider.id), audiences: list); snapshot(provider) }
    [ old, new ]
  end

  def undone
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  def assert_same_for_every_list(provider)
    LISTS.each do |list|
      old, new = both(provider, list)
      assert_same(old, new, "types #{list.inspect}")
    end
  end

  # Only what differs, so a failure can be read.
  def assert_same(old, new, what)
    return pass if old == new

    lines = [ what ]
    lines << "place: #{old[:place]} -> #{new[:place]}" if old[:place] != new[:place]
    lines << "times only before: #{old[:times] - new[:times]}, only now: #{new[:times] - old[:times]}" if old[:times] != new[:times]
    fmt = ->(row) { SESSION_FACTS.zip(row).reject { _2.nil? }.to_h.except("branch_id").to_s }
    (old[:sessions] - new[:sessions]).first(4).each { lines << "  only before: #{fmt.(_1)}" }
    (new[:sessions] - old[:sessions]).first(4).each { lines << "  only now:    #{fmt.(_1)}" }
    lines << "sessions before #{old[:sessions].size}, now #{new[:sessions].size}"
    flunk lines.join("\n")
  end

  # A place with every kind of session the change treats differently.
  def busy_place(audiences: ALL)
    provider, branch = place(audiences: audiences)
    sara, omar = coach(provider), coach(provider)
    women = rule(provider, branch, audience: "women", coach_id: sara.id)
    rule(provider, branch, audience: "kids", weekday: 2, kind: "group", capacity: 6, coach_id: omar.id)
    rule(provider, branch, audience: "men", weekday: 3, published: false)
    rule(provider, branch, audience: "mixed", weekday: 4)
    booked = women.session_slots.order(:starts_at).first
    book(booked)
    paying = women.session_slots.order(:starts_at).second
    book(paying, status: "pending_payment", seat: false)
    women.session_slots.order(:starts_at).third.update!(starts_at: 4.days.from_now.change(hour: 15), ends_at: 4.days.from_now.change(hour: 16),
                                                         rescheduled_at: Time.current, rule_starts_at: women.session_slots.order(:starts_at).third.starts_at)
    women.session_slots.order(:starts_at).fourth.update!(coach_id: omar.id, coach_changed_at: Time.current)
    women.session_slots.order(:starts_at).fifth.update!(status: "cancelled", cancelled_at: Time.current)
    session(provider, branch, at: 2.days.ago, audience: "women")
    session(provider, branch, at: 3.days.from_now, audience: "men")
    closed = session(provider, branch, at: 6.days.from_now, audience: "kids", closed_at: 1.day.ago)
    book(closed)
    session(provider, branch, at: 9.days.from_now, audience: "women", status: "cancelled", cancelled_at: Time.current)
    provider
  end

  test "every list of types saves the same as before, on a place with every kind of session" do
    assert_same_for_every_list(busy_place)
  end

  test "the same from a place that offered fewer types, and from one with no weekly times" do
    assert_same_for_every_list(busy_place(audiences: %w[women kids]))
    provider, branch = place
    session(provider, branch, at: 2.days.from_now, audience: "men")
    assert_same_for_every_list(provider)
  end

  test "the same on random places" do
    random = Random.new(11)
    8.times do
      provider, branch = place(audiences: ALL.sample(random.rand(1..4), random: random))
      people = Array.new(2) { coach(provider) }
      random.rand(1..5).times do |i|
        made = rule(provider, branch, audience: ALL.sample(random: random), weekday: i % 7, kind: %w[private group].sample(random: random), capacity: 4,
                                      published: random.rand < 0.8, coach_id: people.sample(random: random).id, start_time: format("%02d:00", 8 + i), end_time: format("%02d:00", 9 + i))
        made.session_slots.each do |slot|
          case random.rand(6)
          when 0 then book(slot)
          when 1 then book(slot, status: "pending_payment", seat: false)
          when 2 then slot.update!(status: "cancelled", cancelled_at: Time.current)
          end
        end
      end
      random.rand(0..3).times { session(provider, branch, at: random.rand(-5..20).days.from_now, audience: ALL.sample(random: random)) }
      LISTS.sample(4, random: random).each do |list|
        old, new = both(provider, list)
        assert_same(old, new, "random place, types #{list.inspect}")
      end
    end
  end

  test "the comparison sees a mistake" do
    provider = busy_place
    ProviderApp::SessionService.class_eval { alias_method :right_place_types_changed, :place_types_changed }
    ProviderApp::SessionService.class_eval { def place_types_changed(audiences:) = nil }
    old, new = both(provider, %w[women])
    assert_not_equal old, new
  ensure
    ProviderApp::SessionService.class_eval do
      alias_method :place_types_changed, :right_place_types_changed
      remove_method :right_place_types_changed
    end
  end

  test "the provider keeps the new list, unchanged afterwards" do
    provider = busy_place
    ProviderApp::ChangePlaceAudienceOrchestrator.call(provider: provider, audiences: %w[women kids])
    assert_equal [ %w[women kids], "mixed" ], [ provider.audiences, provider.audience ]
    assert_not provider.changed?
  end

  test "as many queries for one weekly time as for twenty" do
    counts = [ 1, 20 ].map do |n|
      provider, branch = place
      n.times { |i| rule(provider, branch, audience: "men", weekday: i % 7, start_time: format("%02d:00", 6 + (i / 7)), end_time: format("%02d:00", 7 + (i / 7))) }
      trips { ProviderApp::ChangePlaceAudienceOrchestrator.call(provider: Provider.find(provider.id), audiences: %w[women]) }.size
    end
    assert_equal counts.first, counts.last
    assert_operator counts.first, :<=, 12
  end

  test "reads no whole table of sessions or weekly times" do
    provider = busy_place
    crowd = Client.create!(phone: "+201099990003", password_hash: HASH, full_name: "Crowd", status: "active")
    Crowd.add(crowd, Subscription.create!(client_id: crowd.id, partner_type: "training", provider_id: provider.id, status: "active", price_piastres: 100,
                                          commission_percent: 10, commission_piastres: 10, starts_at: 1.day.ago, ends_at: 1.day.from_now, sessions_total: 1))
    scans = full_scans { ProviderApp::ChangePlaceAudienceOrchestrator.call(provider: Provider.find(provider.id), audiences: %w[women]) }
    assert_empty scans & %w[session_slots availability_rules bookings providers]
  end

  test "a session of a removed type made between the read and the save is caught: it reads again and none is left" do
    provider = busy_place
    branch = Branch.find_by!(provider_id: provider.id)
    load = ProviderApp::PlaceAudienceContext.method(:load)
    reads = 0
    one_off = lambda do |**asked|
      load.call(**asked).tap { session(provider, branch, at: 12.days.from_now, audience: "men") if (reads += 1) == 1 }
    end
    swap_method(ProviderApp::PlaceAudienceContext, :load, one_off) do
      ProviderApp::ChangePlaceAudienceOrchestrator.call(provider: Provider.find(provider.id), audiences: %w[women])
    end
    assert_equal 2, reads
    assert_empty SessionSlot.where(provider_id: provider.id, audience: "men", booked_count: 0).where("starts_at > ?", Time.current)
  end
end
