module ProviderApp
  # A file for one of a coach's sport documents, from the academy's owner or from the team. Returns the coach's documents as they are now.
  class AddSportFileOrchestrator
    ATTEMPTS = 3
    PREFIX = "sport-documents".freeze
    EXTENSIONS = Admin::BannerImage::EXTENSIONS.merge("application/pdf" => ".pdf").freeze
    Stored = Data.define(:key, :mime, :byte_size, :filename)

    def self.call(...) = new(...).call

    # `input`: from SportFileInputValidator. `by_admin`: the AdminUser who adds it; nil = the owner.
    def initialize(coach:, document_id:, input:, by_admin: nil) = (@coach, @document_id, @input, @by_admin = coach, document_id, input, by_admin)

    # Reads again when another file came or a decision was made between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        save
      rescue SportFileWriter::Changed
        raise ApiError.new(409, "try again") if attempts == ATTEMPTS

        @coach.reload
        retry
      end
      saved = true
      CoachDocumentsDto.load([ @coach.reload ]).for(@coach)
    ensure
      Admin::BannerImage.delete(@stored.key) if @stored && !saved
    end

    private

    def save
      # Load
      documents = CoachDocumentsDto.load([ @coach ]).for(@coach)
      owner = CoachDocumentsContext.owner(@coach.provider_id)

      # Decide
      SportFileRulesValidator.add!(documents, @document_id, @input, coach: @coach)
      change = SportDocumentService.new(@coach, documents).add(@document_id, by_team: !@by_admin.nil?)
      notices = change.opened ? [ CoachNoticeService.new(@coach, owner: owner).sport_opened(change.document) ] : []

      # Save
      @stored ||= store
      SportFileWriter.save!(SportFileMapper.call(@coach, change, notices, now: Time.current, by: @by_admin, stored: @stored))
    end

    def store
      key = "#{PREFIX}/#{SecureRandom.uuid}#{EXTENSIONS.fetch(@input.mime)}"
      Storage.current.put(key, @input.file.read, mime_type: @input.mime)
      @input.file.rewind # the rules read it again when the save has to start over
      Stored.new(key: key, mime: @input.mime, byte_size: @input.byte_size, filename: @input.filename)
    end
  end
end
