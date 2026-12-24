require "support/trips"

# An academy with an owner and two coaches, sessions and bookings, for the sessions list.
module SessionListData
  include Trips

  def make_academy
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @academy.sport_ids = [ sport_id("swimming") ]
    @branch, @zayed = %w[Main Zayed].map { Branch.create!(provider: @academy, name: _1, status: "active") }
    @owner, @sara, @omar = %w[Owner Sara Omar].map.with_index do |name, i|
      GymUser.create!(provider: @academy, name: name, phone: "+20101236000#{i}", password_hash: "x", is_owner: i.zero?, status: "active")
    end
    [ @owner, @sara, @omar ].each { _1.sport_ids = [ sport_id("swimming") ] }
  end

  def session(coach: nil, at: 1.day.from_now, **attrs)
    SessionSlot.create!({ provider: @academy, branch: @branch, coach_id: coach&.id, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 4, sport_id: sport_id("swimming") }.merge(attrs))
  end

  def book(slot, name: "Nour Ali", status: "booked", **attrs)
    client = Client.create!(phone: format("+2010999%05d", @client_number = @client_number.to_i + 1), password_hash: "x", full_name: name)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: status, **attrs)
  end

  def leave(booking, by: "client", **attrs) = booking.tap { _1.update!(status: "cancelled", cancelled_by: by, cancelled_at: Time.current, **attrs) }

  def ask_new_time(booking, created_at:, status:)
    SessionReplacementRequest.create!(booking: booking, provider: booking.provider, client: booking.client, requested_by_type: "client", requested_by_id: booking.client_id,
                                      starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, status: status, early: true, cancel_kind: "client", created_at: created_at)
  end

  def load_list(provider: @academy, window: 7.days.ago..60.days.from_now, **) = ProviderApp::SessionListContext.load(provider_id: provider.id, window: window, **)
  def listed(**) = load_list(**).sessions.map(&:id)

  # Many rows of another provider in every table the list reads, so that reading one whole is never the cheap way.
  # Their members are spread over many places: with all of them in one, Postgres sometimes reads the whole table, rightly.
  def make_others
    other = Provider.create!(name: "Busy", kind: "academy", status: "approved")
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO branches (id, provider_id, name, status, created_at, updated_at) SELECT gen_random_uuid(), '#{other.id}', 'B' || n, 'active', now(), now() FROM generate_series(1, 20000) n;
      INSERT INTO providers (id, name, kind, status, created_at, updated_at) SELECT gen_random_uuid(), 'Busy ' || n, 'academy', 'approved', now(), now() FROM generate_series(1, 2000) n;
      INSERT INTO gym_users (id, provider_id, name, phone, status, is_owner, created_at, updated_at)
        SELECT gen_random_uuid(), p.id, 'M' || n, '+2077' || lpad(n::text, 8, '0'), 'active', false, now(), now()
        FROM (SELECT id, row_number() OVER () AS at FROM providers WHERE name LIKE 'Busy %') p JOIN generate_series(1, 20000) n ON n % 2000 + 1 = p.at;
      INSERT INTO provider_sports (provider_id, sport_id) SELECT id, md5('coachna-sport:padel')::uuid FROM providers WHERE name LIKE 'Busy %';
      INSERT INTO coach_sports (gym_user_id, sport_id) SELECT id, md5('coachna-sport:padel')::uuid FROM gym_users WHERE phone LIKE '+2077%';
      INSERT INTO clients (id, phone, password_hash, full_name) SELECT gen_random_uuid(), '+2066' || lpad(n::text, 8, '0'), 'x', 'Client ' || n FROM generate_series(1, 20000) n;
      INSERT INTO client_children (client_id, first_name, date_of_birth, gender) SELECT id, 'Kid', '2017-01-01', 'male' FROM clients;
      INSERT INTO availability_rules (id, provider_id, branch_id, kind, weekday, start_time, end_time, capacity, published, audience, sport_id, created_at, updated_at)
        SELECT gen_random_uuid(), '#{other.id}', id, 'group', 1, '10:00', '11:00', 5, false, 'mixed', md5('coachna-sport:swimming')::uuid, now(), now() FROM branches WHERE provider_id = '#{other.id}';
      INSERT INTO session_slots (id, provider_id, branch_id, kind, starts_at, ends_at, capacity, booked_count, status, sport_id, created_at, updated_at)
        SELECT gen_random_uuid(), '#{other.id}', id, 'private', now() + interval '1 day', now() + interval '25 hours', 1, 1, 'open', md5('coachna-sport:swimming')::uuid, now(), now() FROM branches, generate_series(1, 2) WHERE provider_id = '#{other.id}';
      INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id) SELECT (SELECT id FROM clients LIMIT 1), id, gen_random_uuid(), provider_id FROM session_slots WHERE provider_id = '#{other.id}';
      INSERT INTO session_replacement_requests (booking_id, provider_id, client_id, requested_by_type, requested_by_id, starts_at, ends_at, status, early, cancel_kind)
        SELECT id, provider_id, client_id, 'client', client_id, now(), now(), 'declined', true, 'client' FROM bookings WHERE provider_id = '#{other.id}';
      ANALYZE;
    SQL
  end
end
