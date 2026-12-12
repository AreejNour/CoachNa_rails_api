module ProviderApp
  # The photo carousel on the coach app's Home: the live banners made for coaches. Owners and
  # academy coaches alike read it. The photos come from the Node API (/home-banners/:id/image).
  class HomeBannersController < BaseController
    def index
      banners = HomeBanner.live(audience: "coach").ordered.limit(HomeBanner::MAX_LIVE_COACH)
      render_success({ banners: banners.map { |banner| banner_json(banner) } })
    end

    private

    def banner_json(banner)
      {
        id: banner.id, titleEn: banner.title_en, titleAr: banner.title_ar,
        tagEn: banner.tag_en, tagAr: banner.tag_ar, ctaEn: banner.cta_en, ctaAr: banner.cta_ar,
        target: banner.target, imagePath: "/home-banners/#{banner.id}/image"
      }
    end
  end
end
