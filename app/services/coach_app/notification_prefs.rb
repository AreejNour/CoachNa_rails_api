module CoachApp
  # Which phone pushes a coach gets (coaches.notification_prefs, read by the Node push worker).
  # In-app notifications are not affected. A key missing from the stored value counts as on.
  module NotificationPrefs
    KEYS = %w[messages newClients reviews].freeze

    def self.call(coach)
      stored = coach.notification_prefs || {}
      KEYS.to_h { |key| [ key, stored[key] != false ] }
    end

    # Changes only the keys given; every value must be a boolean. Returns all three.
    def self.update!(coach, changes)
      Input.invalid! if changes.empty? || !(changes.keys - KEYS).empty?
      Input.invalid! unless changes.values.all? { |value| value == true || value == false }

      coach.with_lock { coach.update!(notification_prefs: call(coach).merge(changes)) }
      call(coach)
    end
  end
end
