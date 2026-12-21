require "test_helper"
require "support/sport_documents"

# Two people on one document at the same moment, on real connections: nothing is rolled back, so it deletes its own rows.
class Admin::SportFileRacesTest < ActiveSupport::TestCase
  include SportDocuments

  self.use_transactional_tests = false
  ROUNDS = 30

  setup do
    @academy = Provider.create!(kind: "academy", name: "Races", status: "approved")
    @coach = @academy.gym_users.create!(name: "Sara", phone: "+201799999999", status: "active", coaches: true, approval_status: "waiting")
                       .tap { _1.sport_ids = [ sport_id("swimming") ] }
    @admins = Array.new(2) { |i| AdminUser.create!(name: "T#{i}", email: "races#{i}@example.com", password: "secret-pass-1") }
  end

  teardown do
    GymUser.where(provider_id: @academy.id).delete_all # their files go with them
    @academy.delete
    AdminUser.where(id: @admins.map(&:id)).delete_all
    OutboxMessage.delete_all
  end

  def together(*jobs)
    go = Queue.new
    threads = jobs.map do |job|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          go.pop
          job.call
        rescue Admin::CoachApprovalDecision::Error, ApiError => e
          e.message
        end
      end
    end
    jobs.size.times { go << true }
    threads.map { |thread| Timeout.timeout(20) { thread.value } }
  end

  def files = SportDocumentFile.where(gym_user_id: @coach.id)

  def deciding(file, version, kind, admin)
    coach = GymUser.find(@coach.id)
    -> { Admin::DecideSportFileOrchestrator.call(coach: coach, file_id: file.id, version: version, decision: kind, reason: "Blurry", admin: admin) && kind }
  end

  test "two admins decide on one file: exactly one decision is saved, and the other hears it" do
    ROUNDS.times do
      files.delete_all
      file = sport_file(@coach, swimming)
      version = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
      said = together(deciding(file, version, :approve, @admins[0]), deciding(file, version, :reject, @admins[1]))
      won = said.grep(Symbol)
      assert_equal 1, won.size, said.inspect
      assert_includes said, Admin::SportFileDecisionValidator::DECIDED
      assert_equal({ approve: "approved", reject: "rejected" }[won.first], file.reload.status)
    end
  end

  test "two uploads for one document: one file is left, and nobody sees an error" do
    ROUNDS.times do |round|
      files.delete_all if round.even? # with and without a file to replace
      jobs = Array.new(2) do
        coach, input = GymUser.find(@coach.id), ProviderApp::SportFileInputValidator.call!(photo)
        -> { ProviderApp::AddSportFileOrchestrator.call(coach: coach, document_id: swimming.id, input: input) && :added }
      end
      assert_equal %i[added added], together(*jobs)
      left = ActiveRecord::Base.uncached { files.to_a } # saved on other connections, so the cache here is old
      assert_equal 1, left.size
      assert Storage.current.read(left.first.file_key)
    end
  end
end
