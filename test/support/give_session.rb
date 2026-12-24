require "support/session_list"

# Giving a session away, moving it and cancelling it as the routes do, for any test.
module ChangesSessions
  def give_session(provider, slot, by:, to:, note: nil)
    input = ProviderApp::GiveSessionInputValidator.call!(session_id: slot.id, coach_id: to&.id, note: note)
    ProviderApp::GiveSessionOrchestrator.call(provider: provider, by: by, input: input)
  end

  def move_session(provider, slot, by:, at:, coach: nil, branch: nil, note: nil)
    input = ProviderApp::MoveSessionInputValidator.call!(session_id: slot.id, starts_at: at.respond_to?(:iso8601) ? at.iso8601 : at, coach_id: coach&.id, branch_id: branch&.id, note: note)
    ProviderApp::MoveSessionOrchestrator.call(provider: provider, by: by, input: input)
  end

  def cancel_session(provider, slot, by:, reason: nil, leaving: false)
    input = ProviderApp::CancelSessionInputValidator.call!(session_id: slot.id, reason: reason, leaving: leaving)
    ProviderApp::CancelSessionOrchestrator.call(provider: provider, by: by, input: input)
  end
end

# A football group of Sara's to give to Omar, in the academy of the sessions list.
module GiveSession
  include SessionListData
  include ChangesSessions

  def make_given(**attrs)
    make_academy
    @academy.sport_ids = [ sport_id("football") ]
    [ @owner, @sara, @omar ].each { _1.sport_ids = [ sport_id("football") ] }
    GymUser.where(provider: @academy).update_all(approval_status: "approved", coaches: true)
    @slot = session(coach: @sara, at: 3.days.from_now, kind: "group", capacity: 200, sport_id: sport_id("football"), **attrs)
  end

  # As the Node API does: a booked or paying client also takes a seat.
  def seat(slot = @slot, **attrs)
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1")
    book(slot, **attrs)
  end

  def context(to: @omar, slot: @slot) = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: slot.id, coach_id: to&.id)
  def change(**) = ProviderApp::SessionChangeDto.new(context(**), provider: @academy, now: Time.current)

  def give(to: @omar, by: @owner, note: nil, slot: @slot) = give_session(@academy, slot, by: by, to: to, note: note)

  # As make_others, for what clients bought.
  def make_other_purchases
    admin = AdminUser.create!(email: "others@coachna.app", name: "Others", password: "Secret123")
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO subscriptions (client_id, status, price_piastres, commission_percent, commission_piastres, starts_at, ends_at, partner_type, provider_id)
        SELECT id, 'active', 1, 0, 0, now(), now(), 'training', gen_random_uuid() FROM clients;
      INSERT INTO payments (client_id, purpose, subscription_id, amount_piastres, provider, status) SELECT client_id, 'subscription', id, 100, 'x', 'paid' FROM subscriptions ON CONFLICT DO NOTHING;
      INSERT INTO payment_refunds (payment_id, amount_piastres, reason, admin_user_id) SELECT id, 1, 'x', '#{admin.id}' FROM payments;
      INSERT INTO outbox_messages (kind, payload, published_at) SELECT 'push', '{}', now() FROM clients;
      -- Group bookings (Node migration 0135): every other purchase is one person of somebody's group, the buyer paying.
      INSERT INTO group_purchases (id, buyer_client_id, provider_id, pay_mode, status, total_piastres, language)
        SELECT s.id, s.client_id, (SELECT id FROM providers LIMIT 1), 'all', 'done', 1, 'en' FROM subscriptions s;
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, subscription_id, full_name, share_piastres, payer)
        SELECT s.id, 0, 'me', s.client_id, s.id, '', 1, 'buyer' FROM subscriptions s;
    SQL
  end

  # A client in the session with what they bought: a package, or this session alone. `ends_at`: of the package.
  def buyer(single: false, ends_at: 60.days.from_now, used: 2, status: "booked", paid: single, **attrs)
    place = seat(status: status, **attrs)
    package = ProviderPackage.create!(provider: @academy, name: "8", duration_days: 30, price_piastres: 100, sport_id: @slot.sport_id) unless single
    bought = Subscription.create!(client: place.client, partner_type: "training", provider_id: @academy.id, provider_package: package, status: "active", price_piastres: 100, commission_percent: 0,
                                  commission_piastres: 0, starts_at: 1.day.ago, ends_at: single ? @slot.ends_at : ends_at, sessions_total: (8 unless single), sessions_used: used)
    Payment.create!(client_id: place.client_id, subscription: bought, purpose: "subscription", amount_piastres: 25_000, provider: "paymob", status: "paid") if paid
    place.update!(subscription_id: bought.id)
    place
  end

  # Another session of theirs at that hour.
  def busy_at(place, at)
    elsewhere = Provider.create!(name: "Elsewhere", kind: "trainer", status: "approved")
    other = session(provider: elsewhere, branch: Branch.create!(provider: elsewhere, name: "There", status: "active"), at: at)
    Booking.create!(client: place.client, child: place.child, slot: other, provider: elsewhere, subscription_id: SecureRandom.uuid, status: "booked")
  end

  def move(at: 5.days.from_now, by: @owner, slot: @slot, **) = move_session(@academy, slot, by: by, at: at, **)

  def cancel(by: @owner, slot: @slot, leaving: true, **) = cancel_session(@academy, slot, by: by, leaving: leaving, **)

  # The same purchase also has a place for the client's child.
  def with_child(place, **attrs)
    kid = ClientChild.create!(client_id: place.client_id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
    SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1")
    Booking.create!(client: place.client, child: kid, slot: @slot, provider: @academy, subscription_id: place.subscription_id, status: "booked", created_at: 1.minute.from_now, **attrs)
  end

  def assert_refused(status, message)
    error = assert_raises(ApiError) { yield }
    assert_equal [ status, message ], [ error.status, error.message ]
    error
  end
end
