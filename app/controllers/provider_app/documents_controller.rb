module ProviderApp
  class DocumentsController < BaseController
    def index
      docs = current_provider.documents.order(:created_at)
      render_success({ documents: docs.map { ProviderApp::DocumentJson.call(_1) } })
    end

    def create
      authorize!("branch.edit", branch: current_provider.branch)
      require_editable!

      file = params[:file]
      CoachApp::Input.invalid! unless file.respond_to?(:read) && file.respond_to?(:content_type)

      attrs  = ProviderApp::DocumentParams.parse(params, file: file)

      # id_front / id_back / commercial_registration are singletons: replace any existing one.
      if %w[id_front id_back commercial_registration].include?(attrs[:kind])
        existing = current_provider.documents.find_by(kind: attrs[:kind])
        if existing
          ProviderApp::DocumentStorage.delete(existing.file_path)
          existing.destroy!
        end
      end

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

    private

    # Documents are locked once the profile is submitted (and stay locked after approval).
    def require_editable!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "documents not editable")
    end

    def owned!(id)
      current_provider.documents.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end
  end
end
