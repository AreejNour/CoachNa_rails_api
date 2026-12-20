module ProviderApp
  # Saves the report. Reported by the same person before: the first one stays, and nothing is wrong.
  class ReportWriter
    def self.save!(row) = ContentReport.insert(row, unique_by: :content_reports_once)
  end
end
