require "support/weekly_times"

# Several people changing weekly times at the same moment, on real connections: nothing is rolled back, so it deletes its own rows.
module WeeklyTimesRaces
  extend ActiveSupport::Concern
  include WeeklyTimes

  Writer = ProviderApp::WeeklyTimesWriter

  included do
    self.use_transactional_tests = false
    setup { make_place }

    teardown do
      SessionReplacementRequest.where(booking_id: Booking.where(provider_id: @provider.id).select(:id)).delete_all
      [ Booking, SessionSlot, AvailabilityRule ].each { _1.where(provider_id: @provider.id).delete_all }
      SportDocumentFile.where(gym_user_id: GymUser.where(provider_id: @provider.id).select(:id)).delete_all
      CoachBranch.where(branch_id: [ @main.id, @zayed.id ]).delete_all
      [ GymUser, Branch, Subscription ].each { _1.where(provider_id: @provider.id).delete_all }
      Client.where(id: @client.id).delete_all
      Provider.where(id: @provider.id).delete_all
    end
  end

  # ---- The others

  # A connection of its own, as another server's.
  def elsewhere
    db = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { { host: _1[:host], port: _1[:port], dbname: _1[:database], user: _1[:username], password: _1[:password] }.compact })
    yield db
  ensure
    db&.close
  end

  # A client's purchase (coaches_api seat-hold.ts): the sessions in id order, refused when one isn't on sale, then booked.
  # `connected` is told when it is about to start; `holding` runs while the sessions are locked.
  def buy(ids, connected: nil, &holding)
    elsewhere do |db|
      connected&.push(true)
      db.exec("BEGIN")
      rows = db.exec_params("SELECT status, closed_at FROM session_slots WHERE id = ANY($1::uuid[]) ORDER BY id FOR UPDATE", [ "{#{ids.join(",")}}" ]).to_a
      holding&.call
      unless rows.size == ids.size && rows.all? { _1["status"] == "open" && _1["closed_at"].nil? }
        db.exec("ROLLBACK")
        next :refused
      end
      ids.each { db.exec_params("INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id, status) VALUES ($1, $2, $3, $4, 'booked')", [ @client.id, _1, @sub.id, @provider.id ]) }
      db.exec_params("UPDATE session_slots SET booked_count = booked_count + 1 WHERE id = ANY($1::uuid[])", [ "{#{ids.join(",")}}" ])
      db.exec("COMMIT")
      :booked
    rescue PG::TRDeadlockDetected
      :deadlock
    end
  end

  # The hourly job (coaches_api extend-weekly.ts): it holds the weekly time, unless somebody else does, and adds a session.
  def hourly_job(rule, &holding)
    elsewhere do |db|
      db.exec("BEGIN")
      time = db.exec_params("SELECT start_time, weekday FROM availability_rules WHERE id = $1 FOR SHARE SKIP LOCKED", [ rule.id ]).first
      holding&.call
      if time
        day = (57..63).map { ZONE.today + _1 }.find { _1.wday == time["weekday"].to_i }
        at = ZONE.local(day.year, day.month, day.day, time["start_time"].to_i)
        db.exec_params(<<~SQL, [ @provider.id, @main.id, rule.id, rule.kind, at.utc.iso8601, (at + 1.hour).utc.iso8601, @sara.id ])
          INSERT INTO session_slots (provider_id, branch_id, rule_id, kind, starts_at, ends_at, capacity, created_at, updated_at, coach_id, sport_id)
          SELECT $1, $2, $3, $4, $5, $6, 8, now(), now(), $7, r.sport_id FROM availability_rules r WHERE r.id = $3 ON CONFLICT DO NOTHING
        SQL
      end
      db.exec("COMMIT")
      time ? :added : :skipped
    end
  end

  # ---- Helpers

  def free = SessionSlot.where(provider_id: @provider.id, status: "open", booked_count: 0).order(:starts_at).to_a
  def bookings_without_session = Booking.where(provider_id: @provider.id).where.not(slot_id: SessionSlot.select(:id)).count

  # Open and empty, but not what its weekly time says.
  def wrong_open_sessions
    rules = AvailabilityRule.where(provider_id: @provider.id).index_by(&:id)
    free.reject(&:closed_at).reject { |slot| rules[slot.rule_id]&.then { _1.published && ProviderApp::SlotGenerator.on_time?(_1, slot) } }
  end

  # Runs `meanwhile` between the read and the first write. Returns how many times it wrote.
  def counting_writes(meanwhile = nil)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, lambda { |rows|
      count += 1
      meanwhile&.call if count == 1
      real.call(rows)
    }) { yield }
    count
  end

  # Starts `other`, waits until it holds its rows, and lets go of them once `block` waits for them.
  def while_held(other)
    held, let_go = Queue.new, Queue.new
    thread = Thread.new { other.call(-> { held << 1; let_go.pop }) }
    held.pop
    waiter = Thread.new { wait_until_somebody_waits; let_go << 1 }
    yield
    [ thread.value, waiter.value ].first
  ensure
    let_go << 1
  end

  def wait_until_somebody_waits
    elsewhere do |db|
      200.times do
        break if db.exec("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'").getvalue(0, 0).to_i.positive?

        sleep 0.01
      end
    end
  end
end
