module ProviderApp
  # Whether a file may be sent for this document of this coach, and whether a coach may be sent to CoachNa again.
  class SportFileRulesValidator
    # A document clients see: photos only, as on their page.
    MIN_WIDTH = 500

    class << self
      # Who may touch the documents at all: the academy's owner, while the academy isn't closed.
      def owner!(user, provider)
        raise ApiError.new(403, "forbidden") unless provider.kind == "academy" && user.is_owner
        raise ApiError.new(409, "coaches not editable") unless SportDocumentService::OPEN_STATUSES.include?(provider.status)
      end

      # `documents`: the coach's, from CoachDocumentsDto#for. `input`: from SportFileInputValidator.
      def add!(documents, document_id, input)
        entry = documents.entry(document_id) || raise(ApiError.new(404, "not found"))
        photo!(input) if entry.document.show_to_clients
      end

      def send_again!(coach, documents)
        raise ApiError.new(409, "coach not rejected") unless coach.approval_status == "rejected"
        raise ApiError.new(409, "documents missing") unless documents.complete?
      end

      private

      def photo!(input)
        raise ApiError.new(400, "invalid file") if input.pdf?

        Admin::BannerImage.check!(input.file, min_width: MIN_WIDTH, landscape: false)
      rescue Admin::BannerImage::Invalid
        raise ApiError.new(400, "invalid file")
      end
    end
  end
end
