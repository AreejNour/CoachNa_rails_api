module ProviderApp
  # The fixed governorate -> area list a branch can sit in (keys only; the apps translate them).
  module Areas
    LIST = {
      "cairo" => %w[nasr_city heliopolis new_cairo maadi zamalek downtown mokattam shorouk madinaty rehab obour ain_shams shubra helwan],
      "giza"  => %w[october sheikh_zayed hadayek_october dokki mohandessin agouza haram faisal giza_square imbaba]
    }.freeze

    # Both blank -> [nil, nil] (clears). Both present -> must be a known governorate with one of
    # its own areas. Anything else is a 400.
    def self.parse(governorate, area)
      return [nil, nil] if governorate.blank? && area.blank?

      CoachApp::Input.invalid! unless governorate.is_a?(String) && area.is_a?(String)
      CoachApp::Input.invalid! unless LIST[governorate]&.include?(area)

      [governorate, area]
    end
  end
end
