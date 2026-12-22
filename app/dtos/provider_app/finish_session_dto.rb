module ProviderApp
  # One session about to be marked finished, as FinishSessionContext found it.
  class FinishSessionDto
    attr_reader :provider, :by, :now

    # `by`: the provider's GymUser, or a CoachNa AdminUser.
    def initialize(context, provider:, by:, now:) = (@context, @provider, @by, @now = context, provider, by, now)

    delegate :session, :version, :places, to: :@context

    def admin? = @by.is_a?(AdminUser)
    def finished? = !session.finished_at.nil?
    def started? = session.starts_at <= @now
    def open? = session.status == "open"

    # The person runs it: it is theirs, or it has no coach and they are the owner (the owner's own sessions may carry none).
    def runs_it? = !admin? && (session.coach_id == @by.id || (session.coach_id.nil? && @by.is_owner))
    def owner? = !admin? && @by.is_owner

    # Never about a coach who deleted their account.
    def coach_deleted? = !session.coach_deleted_at.nil?

    # Who clients are asked about: the academy's coach, else the place.
    def who = (@provider.kind == "academy" && session.coach_name.presence) || @provider.name
  end
end
