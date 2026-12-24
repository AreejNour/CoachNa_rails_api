module Admin
  # The team approves or rejects a file of an academy's coach, or takes back an approval. While the coach waits it tells nobody: the
  # decision on the coach is the one message.
  class DecideSportFileOrchestrator
    ATTEMPTS = 3

    def self.call(...) = new(...).call

    # `version`: the file's, as the page showed it. `decision`: :approve or :reject. `reason`: for the owner, when rejecting.
    def initialize(coach:, file_id:, version:, decision:, admin:, reason: nil)
      @coach, @file_id, @version, @decision, @admin, @reason = coach, file_id, version, decision, admin, reason
    end

    # Reads again when something changed between the read and the save, and then says what happened.
    def call
      reason = CoachApprovalDecision.reason!(@reason) if @decision == :reject
      attempts = 0
      begin
        attempts += 1
        save(reason)
      rescue ProviderApp::SportFileWriter::Changed
        raise CoachApprovalDecision::Error, SportFileDecisionValidator::DECIDED if attempts == ATTEMPTS

        @coach.reload
        retry
      end
    end

    private

    def save(reason)
      # Load
      documents = ProviderApp::CoachDocumentsDto.load([ @coach ]).for(@coach)
      owner = ProviderApp::CoachDocumentsContext.owner(@coach.provider_id)

      # Decide
      file = SportFileDecisionValidator.call!(@coach, documents, file_id: @file_id, version: @version, decision: @decision)
      service = ProviderApp::SportDocumentService.new(@coach, documents)
      change = @decision == :approve ? service.approve(file) : service.reject(file, reason)
      notice = notice(ProviderApp::CoachNoticeService.new(@coach, owner: owner), change)

      # Save
      ProviderApp::SportFileWriter.save!(ProviderApp::SportFileMapper.call(@coach, change, [ notice ].compact, now: Time.current, by: @admin))
      change.document
    end

    # A file rejected: told only for an approved coach. A sport that may have opened (A3, any coach who isn't rejected may hold the
    # academy's set): the writer sends it only if its refresh turned the academy's mark true.
    def notice(service, change)
      if @decision == :reject then (service.file_rejected(change.document, change.reason) if @coach.approval_status == "approved")
      elsif change.opened then service.sport_opened(change.document)
      end
    end
  end
end
