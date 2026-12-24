require "test_helper"

# Packages per branch, lock L1 (Task 0, approved 2026-12-24): switching packages_by and saving a package at the same moment,
# on real connections. Whichever goes first, no package ends up with the other mode's shape.
class ProviderApp::PackagesByRacesTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  self.use_transactional_tests = false

  setup do
    @provider = give_sports(Provider.create!(name: "Race Acad", kind: "academy", status: "approved"), "swimming")
    @maadi = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    @zayed = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "O", phone: "+201099771155", password_hash: HASH, is_owner: true, status: "active")
    give_sports(@owner, "swimming")
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  teardown do
    ProviderPackage.where(provider_id: @provider.id).delete_all
    CoachSport.where(gym_user_id: @owner.id).delete_all
    GymUser.where(provider_id: @provider.id).delete_all
    Branch.where(provider_id: @provider.id).delete_all
    ProviderSport.where(provider_id: @provider.id).delete_all if defined?(ProviderSport)
    Provider.where(id: @provider.id).delete_all
  end

  def elsewhere
    db = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { { host: _1[:host], port: _1[:port], dbname: _1[:database], user: _1[:username], password: _1[:password] }.compact })
    yield db
  ensure
    db&.close
  end

  # Runs `work` in a thread while `db` holds its transaction; lets go after a moment. Returns [the thread's result, whether it waited].
  def while_held(db, &work)
    done = Queue.new
    thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { done << work.call }
    rescue StandardError => e
      done << e
    end
    sleep 0.4
    waited = done.empty?
    db.exec("COMMIT")
    thread.join(10)
    [ done.pop, waited ]
  end

  def switch_to(choice)
    ProviderApp::SavePackagesByOrchestrator.call(provider_id: @provider.id, input: ProviderApp::PackagesByInputValidator::Input.new(packages_by: choice))
    :saved
  end

  def packages_by = Provider.uncached { Provider.find(@provider.id).packages_by }

  test "a package being saved holds the provider: the switch waits, then is refused" do
    elsewhere do |db|
      db.exec("BEGIN")
      # What a package save does under L1: the provider row FOR SHARE, then the package (academy mode: no branch).
      db.exec_params("SELECT packages_by FROM providers WHERE id = $1 FOR SHARE", [ @provider.id ])
      db.exec_params(<<~SQL, [ @provider.id, sport_id("swimming") ])
        INSERT INTO provider_packages (provider_id, name, duration_days, price_piastres, session_count, booking_type, sport_id, created_at, updated_at)
        VALUES ($1, '8 sessions', 30, 120000, 8, 'group', $2, now(), now())
      SQL
      result, waited = while_held(db) { switch_to("branch") }
      assert waited, "the switch must wait for the package save"
      assert_kind_of ApiError, result
      assert_equal [ 409, "Remove your packages first." ], [ result.status, result.message ]
    end
    assert_equal "academy", packages_by
  end

  test "a switch first: the package save waits, then follows the new setting" do
    elsewhere do |db|
      db.exec("BEGIN")
      db.exec_params("UPDATE providers SET packages_by = 'branch', updated_at = now() WHERE id = $1", [ @provider.id ])
      result, waited = while_held(db) do
        post "/provider/packages", params: { name: "8 sessions", durationDays: 30, pricePiastres: 120_000, sessionCount: 8,
                                             bookingType: "group", sport: "swimming" },
                                   headers: { "Authorization" => "Bearer #{@token}" }, as: :json
        [ response.status, response.parsed_body["error"] ]
      end
      assert waited, "the package save must wait for the switch"
      assert_equal [ 400, "invalid branch" ], result
    end
    assert_equal 0, ProviderPackage.where(provider_id: @provider.id).count
  end
end
