# Whether a text has a clear insult in it (config/insults.yml). Mirrors coaches_api src/moderation/insults.ts.
module Insults
  # One spelling for what people write in many: no vowel signs or stretching, one alef, no "fuuuck".
  def self.plain(text)
    letters = text.to_s.downcase.gsub(/[\u064B-\u065F\u0670\u0640]/, "").tr("أإآٱىة", "اااايه").gsub(/(\p{L})\1{2,}/, '\1')
    letters.split(/[^\p{L}]+/).reject(&:empty?).join(" ")
  end

  LIST = YAML.load_file(Rails.root.join("config/insults.yml")).map { plain(_1) }.freeze
  BEFORE = [ "", "و", "ال", "وال" ].freeze

  # Whole words only, also after "and" or "the" in Arabic.
  def self.in?(text)
    words = " #{plain(text)} "
    LIST.any? { |insult| BEFORE.any? { |before| words.include?(" #{before}#{insult} ") } }
  end
end
