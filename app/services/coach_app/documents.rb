module CoachApp
  # A coach's documents. Changes hold a lock on the coach's row, so uploads, removals and
  # submitting for review happen one at a time for each coach. Outside the editable statuses a coach
  # can still upload a document of a type the team marked "needs replacement": the new file takes
  # the flagged one's place and goes back to "in review". An approved coach can also add a
  # certificate; it starts "in review" and leaves the coach's status alone. A certificate upload
  # only replaces one when it names it (replaces_id); otherwise it is added.
  module Documents
    DOWNLOAD_TTL_SECONDS = 300
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

    def self.add(coach, type, file, replaces_id: nil)
      mime_type = DocumentUpload.check!(type, file)
      replaced = replacement_for!(coach, type, replaces_id)
      refuse_unless_uploadable(coach, type, replaced)

      key = "coaches/#{coach.id}/#{type}/#{SecureRandom.uuid}#{DocumentUpload::EXTENSIONS.fetch(mime_type)}"
      Storage.current.put(key, file.read, mime_type: mime_type)

      replaced_keys = []
      begin
        document = coach.with_lock do
          replaced = replacement_for!(coach, type, replaces_id)
          refuse_unless_uploadable(coach, type, replaced)
          replaced_keys = make_room(coach, type, replaced)
          coach.coach_documents.create!(
            type: type, storage_key: key, mime_type: mime_type, size_bytes: file.size,
            review_status: CoachDocument::IN_REVIEW,
            original_name: file.respond_to?(:original_filename) ? DocumentUpload.clean_name(file.original_filename) : nil
          )
        end
      rescue StandardError
        delete_file(key)
        raise
      end
      replaced_keys.each { |old_key| delete_file(old_key) }
      document
    end

    def self.remove(coach, id)
      key = coach.with_lock do
        refuse_unless_editable(coach)
        document = find_owned!(coach, id)
        document.destroy!
        document.storage_key
      end
      delete_file(key)
      nil
    end

    def self.find_owned!(coach, id)
      coach.coach_documents.find_by(id: id) || raise(ApiError.new(404, "document not found"))
    end

    # A signed URL, or the bytes when the storage has no URLs to give.
    def self.download(document)
      url = Storage.current.download_url(document.storage_key, DOWNLOAD_TTL_SECONDS)
      url ? { url: url } : { bytes: Storage.current.read(document.storage_key) }
    rescue Storage::NotFound, Storage::InvalidKey
      raise ApiError.new(404, "document not found")
    end

    # The flagged document the upload names, or nil when it names none. It must be this coach's,
    # flagged "needs replacement", and of the same type.
    def self.replacement_for!(coach, type, id)
      return nil if id.nil?

      document = coach.coach_documents.find_by(id: id, type: type, review_status: CoachDocument::NEEDS_REPLACEMENT) if id.is_a?(String) && id.match?(UUID)
      document || raise(ApiError.new(422, "invalid_replacement"))
    end
    private_class_method :replacement_for!

    # The rows the new upload replaces, deleted; returns their storage keys. A certificate replaces
    # only the one it names and is otherwise added (up to the limit); the other types have a single
    # document, which the upload replaces.
    def self.make_room(coach, type, replaced)
      existing = coach.coach_documents.where(type: type)
      if type == CoachDocument::CERTIFICATE
        existing = CoachDocument.where(id: replaced&.id)
        if replaced.nil? && coach.coach_documents.where(type: type).count >= CoachDocument::MAX_CERTIFICATES
          raise ApiError.new(400, "too many certificates")
        end
      end
      keys = existing.pluck(:storage_key)
      existing.delete_all
      keys
    end
    private_class_method :make_room

    def self.refuse_unless_uploadable(coach, type, replaced)
      return if Coach::EDITABLE_STATUSES.include?(coach.status)
      return if replaced
      return if coach.status == "approved" && type == CoachDocument::CERTIFICATE
      return if type != CoachDocument::CERTIFICATE &&
                coach.coach_documents.exists?(type: type, review_status: CoachDocument::NEEDS_REPLACEMENT)

      refuse_locked
    end
    private_class_method :refuse_unless_uploadable

    def self.refuse_unless_editable(coach)
      refuse_locked unless Coach::EDITABLE_STATUSES.include?(coach.status)
    end
    private_class_method :refuse_unless_editable

    def self.refuse_locked
      raise ApiError.new(409, "documents locked in current state")
    end
    private_class_method :refuse_locked

    # The database no longer points at this file, so failing to delete it only leaves a stray file.
    def self.delete_file(key)
      Storage.current.delete(key)
    rescue StandardError => error
      Rails.logger.error("Could not delete stored file #{key}: #{error.message}")
    end
    private_class_method :delete_file
  end
end
