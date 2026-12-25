module ProviderApp
  class DocumentsController < BaseController
    def index
      docs = current_provider.documents.order(:created_at)
      render_success({ documents: docs.map { ProviderApp::DocumentJson.call(_1) } })
    end

    # `replacesDocumentId` (optional) says which rejected document the new one takes the place of.
    def create
      authorize!("branch.edit", branch: current_provider.branch)
      require_editable! unless replaceable?

      file = params[:file]
      CoachApp::Input.invalid! unless file.respond_to?(:read) && file.respond_to?(:content_type)

      attrs  = ProviderApp::DocumentParams.parse(params, file: file)
      doc, replaced = nil
      Document.transaction do
        replaced = document_to_replace(attrs[:kind])
        replaced&.destroy!
        stored = ProviderApp::DocumentStorage.save(current_provider, file)
        doc = current_provider.documents.create!(
          kind:              attrs[:kind],
          name:              attrs[:name],
          issuer:            attrs[:issuer],
          file_path:         stored[:path],
          original_filename: stored[:original_filename],
          content_type:      stored[:content_type],
          byte_size:         stored[:byte_size],
          status:            "pending"
        )
      end
      ProviderApp::DocumentStorage.delete(replaced.file_path) if replaced

      render_success({ document: ProviderApp::DocumentJson.call(doc) }, status: :created)
    end

    def destroy
      authorize!("branch.edit", branch: current_provider.branch)
      require_editable!

      doc = owned!(params[:id])
      raise ApiError.new(409, "cannot delete an approved document") if doc.status == "approved"
      ProviderApp::DocumentStorage.delete(doc.file_path)
      doc.destroy!
      render_success({})
    end

    def file
      doc = owned!(params[:id])
      raise ApiError.new(404, "not found") unless ProviderApp::DocumentStorage.under_root?(doc.file_path)
      raise ApiError.new(404, "not found") unless File.exist?(doc.file_path)
      response.headers["Cache-Control"] = "no-store"
      send_data File.binread(doc.file_path), type: doc.content_type, disposition: "inline"
    end

    # A link to this document's file that works without the sign-in header for 5 minutes, so a phone can hand a PDF to
    # the browser or a PDF app (the token never goes into an address). See DocumentFilesController.
    def file_link
      doc = owned!(params[:id])
      render_success({ url: "#{request.base_url}/provider/document-files?t=#{CGI.escape(DocumentFileLink.token(doc))}" })
    end

    private

    SINGLETONS = %w[id_front id_back commercial_registration].freeze

    # A document the team rejected can be sent again while the account is live; gyms send none.
    def replaceable?
      current_provider.kind != "gym" && GymUser::BLOCKED_PROVIDER_STATUSES.exclude?(current_provider.status)
    end

    # The document the new one takes the place of, locked; nil when it is an extra one, which only a profile
    # still being filled in takes. There an ID or registration replaces whatever was sent before; afterwards a
    # document has to be rejected first. Without an id, the only rejected certification is meant. A document that
    # can't be replaced (not theirs, another kind, not rejected any more) is a 422, as for nutrition coaches.
    def document_to_replace(kind)
      documents = current_provider.documents.lock
      if params[:replacesDocumentId].present?
        return documents.find_by(id: params[:replacesDocumentId].to_s, kind: kind, status: "rejected") ||
               raise(ApiError.new(422, "invalid_replacement"))
      end

      editable = Provider::EDITABLE_STATUSES.include?(current_provider.status)
      return (documents.find_by(kind: kind) if SINGLETONS.include?(kind)) if editable

      rejected = documents.where(kind: kind, status: "rejected").to_a
      require_editable! if rejected.empty?
      raise ApiError.new(422, "invalid_replacement") if rejected.many?
      rejected.first
    end

    # Documents are locked once the profile is submitted (and stay locked after approval), save for replacing a
    # rejected one (see above).
    def require_editable!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "documents not editable")
    end

    def owned!(id)
      current_provider.documents.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end
  end
end
