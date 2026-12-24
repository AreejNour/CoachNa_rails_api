module ProviderApp
  # A1: PATCH /provider/coach-visibility { showCoaches: } — an academy's owner shows or hides its coaches from clients.
  # An academy's other coaches can't (BaseController). Layers (CLAUDE.md, "Simple save"): input validator, when hiding the
  # owner's sets (OwnerDocumentSetContext + CoachVisibilityRulesValidator, A3), then one versioned update (CoachVisibilityWriter).
  class CoachVisibilityController < BaseController
    # JSON wrapping would nest the body under "coach_visibility"; the key is read from the top level.
    wrap_parameters false

    def update
      raise ApiError.new(409, "academies only") unless current_provider.kind == "academy"

      input = CoachVisibilityInputValidator.call!(params)
      # A3: hiding needs the owner's own set of every per-coach sport (409 "Upload your own documents for {sport} first.").
      unless input.show
        CoachVisibilityRulesValidator.call!(OwnerDocumentSetContext.missing_sports(provider_id: current_provider.id),
                                            owner_coaches: OwnerDocumentSetContext.owner_coaches?(provider_id: current_provider.id))
      end
      version = Provider.where(id: current_provider.id).pick(Arel.sql("xmin::text"))
      CoachVisibilityWriter.save!(provider_id: current_provider.id, version: version, show: input.show)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    rescue CoachVisibilityWriter::Changed
      raise ApiError.new(409, "changed, try again")
    end
  end
end
