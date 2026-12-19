module ProviderApp
  # Whether this account may be deleted now, from what was loaded. The password first, so nothing else is told to
  # someone who doesn't know it.
  class DeleteAccountRulesValidator
    def self.call!(account, input) = new(account, input).call!

    def initialize(account, input) = (@account, @input = account, input)

    def call!
      refuse!(404, "not found") if @account.nil? || @account.deleted?
      refuse!(403, "forbidden") if @account.gym?
      # 422 like changing the password or the email: a 401 would sign the app out.
      refuse!(422, "wrong_password") unless CoachApp::Password.verify(@input.password, @account.user.password_hash.to_s)
      booked_ahead!
      sport_in_use!
    end

    private

    # An academy coach's booked sessions go to a colleague first: only the owner can give them away. A private coach has no
    # colleague and an owner takes every coach along, so theirs are cancelled with the account, once they have seen which:
    # `cancel_booked` is the count they saw, and a count that has changed shows the new list.
    def booked_ahead!
      taken = @account.taken_sessions
      return if taken.empty? || (@account.owner? && @input.cancel_booked == taken.size)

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
    def stranded(taught) = @account.packages.count { !_1.sport.nil? && taught.exclude?(_1.sport) }

    def refuse!(status, message, **extra) = raise(ApiError.new(status, message, **extra))
  end
end
