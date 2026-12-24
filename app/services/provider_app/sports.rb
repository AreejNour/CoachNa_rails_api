module ProviderApp
  # The sports a private coach or academy can teach: the `sports` table (Node migration 0116), which CoachNa controls.
  # The apps send and receive keys; inside the server a sport is its id.
  #
  # Key to id: one indexed lookup (`sports.key` unique index) per request that sends sports. Approved 2026-12-21 (D4).
  module Sports
    MAX = 5

    # The id of one key from a request; an unknown key is a 400.
    def self.id_of!(key) = ids_of!([ key ]).first

    # The ids of these keys, in the order sent, in one query (none for an empty list); an unknown key is a 400.
    def self.ids_of!(keys)
      CoachApp::Input.invalid! unless keys.is_a?(Array) && keys.all? { |key| key.is_a?(String) }
      return [] if keys.empty?

      found = Sport.where(key: keys.uniq).pluck(:key, :id).to_h
      keys.map { |key| found[key] || CoachApp::Input.invalid! }
    end

    # A private coach picks exactly one sport. An academy sends its list: at least one, no duplicates.
    # Gyms don't have sports. Anything else is a 400. Returns ids.
    def self.parse(value, kind:)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.uniq.size == value.size

      case kind
      when "trainer" then CoachApp::Input.invalid! unless value.size == 1
      when "academy" then CoachApp::Input.invalid! if value.empty?
      else CoachApp::Input.invalid!
      end
      ids_of!(value)
    end

    # A coach's own sports (academies): 0-5 known keys, no duplicates. Returns ids.
    def self.parse_coach(value)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.uniq.size == value.size && value.size <= MAX
      ids_of!(value)
    end

    # Whether a provider's sports are enough to submit for review. An academy needs a sport of its own
    # (provider_sports), and every coaching member, if it has any, needs a sport. A4: no coaching member is needed to submit;
    # going live needs one (Admin::ProviderGoLive).
    def self.complete?(provider)
      case provider.kind
      when "trainer" then provider.sport_ids.size == 1
      when "academy"
        return false if provider.sport_ids.empty?

        coaching = provider.gym_users.coaching.includes(:coach_sports).to_a
        coaching.all? { |member| member.coach_sports.any? }
      else true
      end
    end
  end
end
