# Enough rows of other places that Postgres uses the indexes as it would live.
module Crowd
  def self.add(client, subscription)
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      CREATE TEMP TABLE crowd ON COMMIT DROP AS SELECT gen_random_uuid() AS id, n FROM generate_series(1, 3000) n;
      INSERT INTO providers (id, name, kind, status, created_at, updated_at) SELECT id, 'Place ' || n, 'academy', 'approved', now(), now() FROM crowd;
      INSERT INTO branches (provider_id, name, status, created_at, updated_at) SELECT id, 'B' || b, 'active', now(), now() FROM crowd, generate_series(1, 3) b;
      INSERT INTO gym_users (provider_id, name, phone, is_owner, coaches, status, created_at, updated_at)
        SELECT id, 'C' || c, 'crowd-' || n || '-' || c, c = 1, true, 'active', now(), now() FROM crowd, generate_series(1, 4) c;
      INSERT INTO provider_sports (provider_id, sport_id) SELECT id, md5('coachna-sport:padel')::uuid FROM crowd;
      INSERT INTO coach_sports (gym_user_id, sport_id) SELECT m.id, md5('coachna-sport:padel')::uuid FROM gym_users m JOIN crowd ON crowd.id = m.provider_id;
      INSERT INTO coach_branches (gym_user_id, branch_id) SELECT m.id, b.id FROM gym_users m JOIN branches b ON b.provider_id = m.provider_id JOIN crowd ON crowd.id = m.provider_id;
      INSERT INTO availability_rules (id, provider_id, branch_id, coach_id, kind, weekday, start_time, end_time, capacity, published, audience, sport_id, created_at, updated_at)
        SELECT gen_random_uuid(), m.provider_id, (SELECT id FROM branches b WHERE b.provider_id = m.provider_id LIMIT 1), m.id, 'group', d, '17:00', '18:00', 8, true, 'mixed', md5('coachna-sport:padel')::uuid, now(), now()
        FROM gym_users m JOIN crowd ON crowd.id = m.provider_id, generate_series(0, 2) d;
      INSERT INTO session_slots (id, provider_id, branch_id, coach_id, rule_id, kind, starts_at, ends_at, capacity, booked_count, sport_id, created_at, updated_at)
        SELECT gen_random_uuid(), r.provider_id, r.branch_id, r.coach_id, r.id, 'group', now() + w * interval '7 days', now() + w * interval '7 days' + interval '1 hour', 8, 1, r.sport_id, now(), now()
        FROM availability_rules r JOIN crowd ON crowd.id = r.provider_id, generate_series(1, 2) w;
      INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id)
        SELECT '#{client.id}', s.id, '#{subscription.id}', s.provider_id FROM session_slots s JOIN crowd ON crowd.id = s.provider_id;
      ANALYZE providers; ANALYZE branches; ANALYZE gym_users; ANALYZE provider_sports; ANALYZE coach_sports; ANALYZE coach_branches; ANALYZE availability_rules; ANALYZE session_slots; ANALYZE bookings;
    SQL
  end
end
