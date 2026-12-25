module ProviderApp
  # GET /provider/document-files?t=<token>: one provider document's file, opened from a 5-minute link that
  # DocumentsController#file_link made for its own provider. No sign-in header: the signed token is the permission.
  class DocumentFilesController < ActionController::API
    def show
      doc = DocumentFileLink.document(params[:t])
      return head(:not_found) unless doc && DocumentStorage.under_root?(doc.file_path) && File.exist?(doc.file_path)

      response.headers["Cache-Control"] = "no-store"
      send_data File.binread(doc.file_path), type: doc.content_type, disposition: "inline"
    end
  end
end
