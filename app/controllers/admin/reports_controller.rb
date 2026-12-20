module Admin
  # What clients and coaches reported: messages of the training chat and reviews. The team hides the thing, or closes the report as fine.
  class ReportsController < BaseController
    INLINE_MIMES = %w[image/jpeg image/png image/webp].freeze

    def index
      @status = params[:status] == "closed" ? "closed" : "open"
      @page = [ params[:page].to_i, 1 ].max
      found = ReportsContext.page(status: @status, number: @page)
      @reports = found.rows.map { ReportDto.new(_1) }
      @total = found.total
      @total_pages = [ (@total / ReportsContext::PER_PAGE.to_f).ceil, 1 ].max
    end

    def decide
      outcome = ReportDecisionInputValidator.call!(params)
      report = ReportsContext.one(params[:id]) || raise(ApiError.new(404, "not found"))
      if ReportDecisionWriter.save!(report: report, outcome: outcome, admin_id: current_admin.id)
        redirect_to admin_reports_path, notice: outcome == "hidden" ? "Hidden. Nobody in the apps sees it any more." : "Closed as fine."
      else
        redirect_to admin_reports_path, alert: "Somebody in the team decided on this report already."
      end
    rescue ApiError => error
      head error.status
    end

    # The photo of a reported message, also after it was hidden.
    def photo
      report = ContentReport.find_by(id: params[:id], target_type: "message")
      message = report && Message.find_by(id: report.target_id)
      return head :not_found unless message&.photo?

      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      url = Storage.current.download_url(message.attachment_key, 300)
      return redirect_to(url, allow_other_host: true) if url

      mime = message.attachment_mime.to_s.downcase
      safe = INLINE_MIMES.include?(mime)
      send_data Storage.current.read(message.attachment_key), type: safe ? mime : "application/octet-stream", disposition: safe ? "inline" : "attachment"
    rescue Storage::NotFound, Storage::InvalidKey
      head :not_found
    end
  end
end
