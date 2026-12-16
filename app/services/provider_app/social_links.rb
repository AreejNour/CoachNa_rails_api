module ProviderApp
  # An academy's social pages, for CoachNa's team only: never in anything a client reads. Each is a user name or a link.
  module SocialLinks
    KEYS = %w[instagram facebook tiktok].freeze
    MAX = 200

    def self.parse(given)
      CoachApp::Input.invalid! unless given.respond_to?(:key?)

      KEYS.each_with_object({}) do |key, links|
        value = given[key]
        next if value.nil? || (value.is_a?(String) && value.strip.empty?)

        links[key] = CoachApp::Input.trimmed(value, max: MAX)
        raise ApiError.new(400, "invalid social link") unless url(key, links[key])
      end
    end

    def self.json(provider) = KEYS.index_with { provider.social_links[_1] }

    # Where the admin's link goes, or nil when it isn't one that can be opened. Only https to that network's own site.
    def self.url(key, value)
      host = { "instagram" => "instagram.com", "facebook" => "facebook.com", "tiktok" => "tiktok.com" }.fetch(key)
      name = value.to_s.delete_prefix("@")
      return "https://www.#{host}/#{'@' if key == 'tiktok'}#{name}" if name.match?(/\A[\w.]{1,60}\z/)

      uri = URI.parse(value.match?(%r{\Ahttps?://}i) ? value : "https://#{value}")
      uri.host.to_s.downcase.then { _1 == host || _1.end_with?(".#{host}") } ? "https://#{uri.host}#{uri.request_uri}" : nil
    rescue URI::InvalidURIError
      nil
    end
  end
end
