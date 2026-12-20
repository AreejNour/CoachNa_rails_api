module ProviderApp
  # Only what a client wrote and people can still see.
  class ReportRulesValidator
    def self.call!(reported)
      raise ApiError.new(404, "not found") if reported.nil? || reported.hidden
      raise ApiError.new(409, "own content") unless reported.by_client
    end
  end
end
