module Admin
  # Whether the team's decision on a coach's file still stands, from what was loaded.
  class SportFileDecisionValidator
    REPLACED = "This file was replaced, or isn't asked for any more. Look at the page again.".freeze
    DECIDED = "Somebody in the team decided on this file already.".freeze

    # `documents`: the coach's, from CoachDocumentsDto#for. `version`: of the file the page showed. Returns the file.
    def self.call!(coach, documents, file_id:, version:, decision:)
      refuse!("This coach was removed.") if coach.status == "removed"
      file = documents.file(file_id) || refuse!(REPLACED)
      refuse!(DECIDED) unless file[:row_version] == version.to_s && (file.status == "waiting" || (decision == :reject && file.status == "approved"))
      file
    end

    def self.refuse!(message) = raise(CoachApprovalDecision::Error, message)
  end
end
