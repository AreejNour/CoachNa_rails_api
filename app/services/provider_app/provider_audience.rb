module ProviderApp
  # A provider (academy / private coach) declares the session types it offers: any mix of mixed, women,
  # men and kids. Each session is for one of them; with only one type, every session gets it.
  module ProviderAudience
    module_function

    # The type every session gets, or nil when each session chooses.
    def only(provider)
      provider.audiences.first if provider.audiences.one?
    end

    # What a session starts as when nothing was chosen.
    def default_for(provider)
      provider.audiences.include?("mixed") ? "mixed" : provider.audiences.first
    end

    # The type a session is saved with. Refuses one the provider doesn't offer, rather than open it to others.
    def for_session(provider, requested)
      return only(provider) if only(provider)
      raise ApiError.new(400, "audience not offered") unless provider.audiences.include?(requested)

      requested
    end

    # A list of types, or one value as older apps send it (mixed = every type). In the order of AUDIENCES.
    def parse(value)
      list = value.is_a?(Array) ? value : (value == "mixed" ? Provider::AUDIENCES : [ value ])
      CoachApp::Input.invalid! unless list.any? && (list - Provider::AUDIENCES).empty?

      Provider::AUDIENCES & list
    end

    # Sets the types the place offers, and what that means for its weekly times and sessions ahead (ChangePlaceAudienceOrchestrator):
    # rules and upcoming unbooked slots of a type no longer offered move to the first one that is. Booked and held sessions keep their
    # type, clients and seats and take nobody new; past ones are never touched. Adding types rewrites nothing.
    def set!(provider, value) = ChangePlaceAudienceOrchestrator.call(provider: provider, audiences: parse(value))
  end
end
