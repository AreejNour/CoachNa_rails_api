require "test_helper"
require "support/sport_documents"
require "support/documents_mark"

# A3 Task 3 step 6: two saves at the same moment in one academy, on real connections. The admin approves Omar's last card
# while the owner removes Sara, the other holder of swimming's set. Each refresh locks the academy's provider_sports rows
# first, so the one that waits computes from what the other committed: the mark ends as option A says. Without the lock the
# removal computes "nobody holds it" (it can't see Omar's uncommitted approval) and that answer is saved last.
class ProviderApp::DocumentsMarkRacesTest < ActiveSupport::TestCase
  include SportDocuments
  include DocumentsMark

  self.use_transactional_tests = false
  ROUNDS = 3

  teardown do
    Provider.where(name: "Race Pool").find_each do |place|
      OutboxMessage.where("payload->'to'->>'id' IN (?)", place.gym_users.ids.presence || [ SecureRandom.uuid ]).delete_all
      SportDocumentFile.where(provider_id: place.id).delete_all
      GymUser.where(provider_id: place.id).delete_all
      Branch.where(provider_id: place.id).delete_all
      place.delete
    end
    AdminUser.where("email LIKE 'race-%'").delete_all
  end

  def make_place
    @admin = AdminUser.create!(name: "Team", email: "race-#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @academy = give_sports(Provider.create!(kind: "academy", name: "Race Pool", status: "approved"), :swimming)
    Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = member("Nour", is_owner: true, coaches: false)
    @sara = member("Sara").tap { give_sports(_1, :swimming) }
    @omar = member("Omar").tap { give_sports(_1, :swimming) }
    swim_set!(@sara)
    sport_file(@omar, swimming("Lifeguard card"), "approved")
    @last = sport_file(@omar, swimming("Swim instructor card"), "waiting")
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
  end

  def member(name, **attrs)
    @academy.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", coaches: true, **attrs)
  end

  # The approval holds its transaction open for a moment after its refresh, so the removal runs its refresh meanwhile.
  def slow_approval
    original = ProviderApp::DocumentsMark.method(:refresh!)
    slow = lambda do |**kwargs|
      result = original.call(**kwargs)
      sleep(0.4) if Thread.current[:slow_mark]
      result
    end
    swap_method(ProviderApp::DocumentsMark, :refresh!, slow) { yield }
  end

  def together(*jobs)
    threads = jobs.map.with_index do |job, i|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          sleep(0.1 * i)
          job.call
        rescue ApiError => e
          e.message
        end
      end
    end
    threads.map { |thread| Timeout.timeout(20) { thread.value } }
  end

  test "approving one holder's last card while the owner removes the other holder leaves the right mark" do
    ROUNDS.times do |round|
      make_place
      approve = lambda do
        Thread.current[:slow_mark] = true
        version = SportDocumentFile.where(id: @last.id).pick(Arel.sql("xmin::text"))
        Admin::DecideSportFileOrchestrator.call(coach: GymUser.find(@omar.id), file_id: @last.id, version: version, decision: :approve, admin: @admin)
      end
      remove = -> { ProviderApp::RemoveCoachOrchestrator.call(provider: Provider.find(@academy.id), coach: GymUser.find(@sara.id)) }
      slow_approval { together(approve, remove) }
      assert_equal [ "removed", "approved" ], [ @sara.reload.status, @last.reload.status ], "round #{round}: both saves ran"
      assert_equal academy_set_approved_a(@academy.id, sport_id("swimming")), swim_mark(@academy), "round #{round}: mark against option A"
      assert swim_mark(@academy), "round #{round}: Omar holds the set"
      teardown
    end
  end
end
