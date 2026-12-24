module ProviderApp
  # A1 + A3: while coaches are hidden the owner is the only holder of every set, so hiding them (and, while hidden, adding a
  # sport) needs the owner's own set of each per-coach sport. Owner's decision 2026-12-23: and the owner must coach (also to
  # send sport documents, and to stop coaching while hidden). `missing`: OwnerDocumentSetContext.missing_sports.
  module CoachVisibilityRulesValidator
    OWNER_MUST_COACH = "To hide your coaches, you need to coach too. Turn on coaching for yourself and add your documents first.".freeze

    def self.call!(missing, owner_coaches: true)
      owner_must_coach! unless owner_coaches
      return if missing.empty?

      raise ApiError.new(409, "Upload your own documents for #{missing.first.name_en} first.", sports: missing.map(&:key))
    end

    def self.owner_must_coach! = raise(ApiError.new(409, OWNER_MUST_COACH))
  end
end
