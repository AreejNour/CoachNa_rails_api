require "test_helper"

# B, CLAUDE.md §8: an owner and the admin saving a place's age rules at the same moment. The save takes the place's row
# FOR NO KEY UPDATE first (L1, approved 2026-12-23): the second waits, then replaces the first's whole list. Never a mix.
class ProviderApp::SaveAgeRulesRaceTest < ActiveSupport::TestCase
  # The two saves run on their own connections, so the rows must really be committed.
  self.use_transactional_tests = false

  Rule = ProviderApp::AgeRulesInputValidator::Rule
  Input = ProviderApp::AgeRulesInputValidator::Input

  setup { @place = Provider.create!(name: "Race Academy", kind: "academy", status: "approved") }
  teardown { Provider.where(id: @place.id).delete_all } # its rules go with it (ON DELETE CASCADE)

  def list(*ranges) = Input.new(rules: ranges.map { |min, max| Rule.new(sport_id: nil, min: min, max: max, private_ok: true, group_ok: true, with_adults_ok: false) })
  def saved = ProviderAgeRule.where(provider_id: @place.id).order(:min_age).pluck(:min_age, :max_age)

  test "the second save waits for the first, then its list wins whole" do
    first_holds = Queue.new
    let_go = Queue.new
    owner = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          ProviderApp::AgeRulesWriter.lock_place!(@place.id)
          ProviderApp::AgeRulesWriter.save!(provider_id: @place.id, rows: ProviderApp::AgeRulesMapper.call(provider_id: @place.id, input: list([ 3, 6 ], [ 7, 12 ], [ 13, 17 ]), now: Time.current))
          first_holds << true
          let_go.pop # the admin's save starts while this one is still open
        end
      end
    end
    first_holds.pop
    admin_done = Queue.new
    admin = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ProviderApp::SaveAgeRulesOrchestrator.call(provider: @place, input: list([ 4, 8 ], [ 9, 14 ]))
        admin_done << true
      end
    end
    sleep 0.3
    waited = admin_done.empty?
    let_go << true # always: the owner's transaction must end whatever happened
    [ owner, admin ].each { _1.join(10) }
    assert waited, "the admin's save must wait for the owner's lock"
    assert_equal [ [ 4, 8 ], [ 9, 14 ] ], saved
  end
end
