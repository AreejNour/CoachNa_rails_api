module ProviderApp
  # Whether this account may be deleted, from what was loaded. The password first, so nothing else is told to someone who
  # doesn't know it. An owner or private coach whose clients still have what they paid for isn't refused: the orchestrator
  # sets the deletion for later (DeletionDateService).
  class DeleteAccountRulesValidator
    # The hourly finish found nothing to do for this place now: not asked any more, or something still left.
    NotDue = Class.new(StandardError)

    def self.call!(account, input, plan) = new(account, input, plan).call!

    def initialize(account, input, plan) = (@account, @input, @plan = account, input, plan)

    def call!
      refuse!(404, "not found") if @account.nil? || @account.deleted?
      refuse!(403, "forbidden") if @account.gym?
      return due! if @input.system

      # 422 like changing the password or the email: a 401 would sign the app out.
      refuse!(422, "wrong_password") unless CoachApp::Password.verify(@input.password, @account.user.password_hash.to_s)
      booked_ahead!
      sport_in_use!
    end

    private

    def due!
      raise NotDue unless @account.owner? && @account.provider.deletion_requested_at && @plan.date.nil?
    end

    # An academy coach's booked sessions go to a colleague first: only the owner can give them away.
    def booked_ahead!
      taken = @account.taken_sessions
      return if taken.empty? || @account.owner?

      shown = @account.shown_taken.map { { id: _1.id, startsAt: _1.starts_at.iso8601, branchId: _1.branch_id, coachId: _1.coach_id } }
      refuse!(409, "booked sessions ahead", count: taken.size, booked: shown)
    end

    # An academy coach leaving takes their sports with them: refused when clients still use a package of a sport nobody
    # else here teaches (as when the owner removes a coach, SessionSport.changing!).
    def sport_in_use!
      return if @account.owner?

      newly = stranded(@account.package_sports(leaving: @account.user.id)) - stranded(@account.package_sports)
      refuse!(409, "sport in use", sessions: 0, packages: newly) if newly.positive?
    end

    # Packages clients still use of a sport not in +taught+.
    def stranded(taught) = @account.packages.count { !_1.sport_id.nil? && taught.exclude?(_1.sport_id) }

    def refuse!(status, message, **extra) = raise(ApiError.new(status, message, **extra))
  end
end
