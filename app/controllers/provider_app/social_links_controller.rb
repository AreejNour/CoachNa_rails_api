module ProviderApp
  # An academy owner's social pages: PATCH with { instagram, facebook, tiktok }, each a text or null. Open at any time
  # the owner works in the app, with no review.
  class SocialLinksController < BaseController
    def update
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner
      raise ApiError.new(409, "not editable") unless SportDocumentService::OPEN_STATUSES.include?(current_provider.status)

      current_provider.update!(social_links: SocialLinks.parse(params))
      render_success({ provider: ProviderJson.call(current_provider) })
    end
  end
end
