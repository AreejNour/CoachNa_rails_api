module ProviderApp
  # What the academy (or the private coach, or the gym) offers: types of sessions, and sports.
  class AcademyService
    Allowed = Data.define(:provider, :sports) do
      # The type a weekly time is saved with. 400 for one that isn't offered.
      def audience(asked) = ProviderAudience.for_session(provider, asked)

      # The sport of a new or edited time; `current` is the one it has, or the time it replaces had. 400 for one that isn't
      # taught, or when there are several and none was chosen. A gym's never have one.
      def sport(asked, current: nil)
        provider.kind == "gym" ? nil : kept_sport(asked, current: current)
      end

      # The sport of a private hour that stays, saved along with the others.
      def kept_sport(asked, current:) = SessionSport.pick(sports, asked, current: current)
    end

    def initialize(week) = @week = week

    # The sport ids a weekly time can have (sports table design, rule 1): a private coach's one sport; at an academy, the
    # coach's own (no coach = the owner); a gym none. From what the context loaded: no query.
    def allowed
      provider = @week.provider
      coach = @week.coach || @week.owner
      sports = case provider.kind
      when "trainer" then @week.place_sport_ids
      # A4: a time with no coach may be any sport the academy offers (its provider_sports); its coach is chosen later.
      when "academy" then @week.no_coach? ? @week.place_sport_ids : (coach ? @week.sport_ids_of(coach) : [])
      else []
      end
      Allowed.new(provider: provider, sports: sports)
    end
  end
end
