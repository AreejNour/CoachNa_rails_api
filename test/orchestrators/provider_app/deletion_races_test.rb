require "test_helper"
require "support/delete_account"

# "Keep my account" and the hourly finish at the same moment, on real connections: nothing is rolled back, so it deletes its
# own rows.
class ProviderApp::DeletionRacesTest < ActiveSupport::TestCase
  include DeleteAccount

  self.use_transactional_tests = false
  ROUNDS = 20

  teardown do
    places = Provider.where(name: "Place").ids
    people = GymUser.where(provider_id: places).ids
    clients = Subscription.where(provider_id: places).pluck(:client_id)
    Payment.where(client_id: clients).delete_all
    [ Notification.where(recipient_id: people + clients), OutboxMessage.all, ProviderStatusChange.where(provider_id: places),
      CoachBranch.where(gym_user_id: people), Subscription.where(provider_id: places), ProviderPackage.where(provider_id: places),
      Branch.where(provider_id: places), GymUser.where(id: people), Provider.where(id: places), Client.where(id: clients) ].each(&:delete_all)
  end

  def together(*jobs)
    go = Queue.new
    threads = jobs.map do |job|
      Thread.new { ActiveRecord::Base.connection_pool.with_connection { go.pop; job.call } }
    end
    jobs.size.times { go << true }
    threads.map { |thread| Timeout.timeout(20) { thread.value } }
  end

  test "keep and the hourly finish at once: kept or deleted, never both" do
    outcomes = Hash.new(0)
    ROUNDS.times do |i|
      make_place(kind: "trainer")
      package(used: 8)
      @provider.update_columns(deletion_requested_at: Time.current)
      owner, place = @owner, @provider
      keep = -> { sleep(i % 5 * 0.001); ProviderApp::DeletionRequestWriter.keep!(provider_id: place.id, now: Time.current) }
      finish = lambda do
        ProviderApp::DeleteAccountOrchestrator.call(user: ProviderApp::FinishDeletionsOrchestrator::Owner.new(id: owner.id), input: ProviderApp::DeleteAccountInputValidator::SYSTEM)
        :deleted
      rescue ProviderApp::DeleteAccountRulesValidator::NotDue
        :waiting
      end
      kept, finished = together(keep, finish)
      place.reload
      if finished == :deleted
        assert_equal [ false, "deleted" ], [ kept, place.status ]
      else
        assert_equal [ true, "approved", nil ], [ kept, place.status, place.deletion_requested_at ]
      end
      outcomes[finished] += 1
    end
    assert_equal ROUNDS, outcomes.values.sum
  end
end
