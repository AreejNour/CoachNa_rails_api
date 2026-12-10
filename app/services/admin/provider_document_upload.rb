module Admin
  # An admin attaches one verification document to a private coach or academy after creation, for the
  # record (approved at once, like documents attached at creation). The kinds allowed and the file rules
  # are the creation form's. An ID or a commercial registration replaces the one already there, as in
  # the coach app; certifications add up.
  module ProviderDocumentUpload
    class Invalid < StandardError; end

    SINGLETONS = %w[id_front id_back commercial_registration].freeze

    def self.call(provider:, params:)
      Admin::ProviderEditing.check!(provider)
      params = params.to_unsafe_h if params.respond_to?(:to_unsafe_h)
      params = params.to_h.with_indifferent_access
      kind = params[:kind].to_s
      file = params[:file]

      allowed = Admin::ProviderCreation::DOCUMENT_KINDS.fetch(provider.kind)
      raise Invalid, "Choose the document type." unless allowed.include?(kind)
      raise Invalid, "Choose a file." unless file.respond_to?(:read) && file.respond_to?(:content_type) && file.respond_to?(:size)

      name, issuer = certification_text(params) if kind == "certification"
      begin
        ProviderApp::DocumentParams.parse({ kind: kind, name: name, issuer: issuer }, file: file)
      rescue ApiError
        raise Invalid, "The file must be a JPG, PNG or PDF up to 10 MB."
      end

      store!(provider, kind, name, issuer, file)
    end

    def self.store!(provider, kind, name, issuer, file)
      stored = ProviderApp::DocumentStorage.save(provider, file)
      replaced = nil
      document = Provider.transaction do
        if SINGLETONS.include?(kind)
          replaced = provider.documents.find_by(kind: kind)
          replaced&.destroy!
        end
        provider.documents.create!(
          kind: kind, name: name, issuer: issuer, file_path: stored[:path],
          original_filename: stored[:original_filename], content_type: stored[:content_type],
          byte_size: stored[:byte_size], status: "approved"
        )
      end
      # Only once the new row is committed: a failed save keeps the old file.
      delete_file(replaced.file_path) if replaced
      document
    rescue StandardError => error
      delete_file(stored[:path]) if stored && !document
      raise if error.is_a?(Invalid)

      Rails.logger.error("[provider_document_upload] failed: #{error.class}")
      raise Invalid, "Could not save the document. Please try again."
    end
    private_class_method :store!

    def self.certification_text(params)
      max = Admin::ProviderCreation::CERTIFICATION_TEXT_MAX
      [ CoachApp::Input.trimmed(params[:certification_name].to_s, max: max),
        CoachApp::Input.trimmed(params[:certification_issuer].to_s, max: max) ]
    rescue ApiError
      raise Invalid, "Certification needs a name and issuer."
    end
    private_class_method :certification_text

    def self.delete_file(path)
      ProviderApp::DocumentStorage.delete(path)
    rescue StandardError => error
      Rails.logger.error("Could not delete stored document #{path}: #{error.class}")
    end
    private_class_method :delete_file
  end
end
