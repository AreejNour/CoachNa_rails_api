module ProviderApp
  # Photos of a branch (up to MAX each): add, remove, choose the cover. Shared by the provider API and the admin panel.
  # Callers check who may do it; this applies the rules. Not reviewed before they show: the admin can
  # remove any of them on the provider's page.
  module ProviderPhotos
    class Full < StandardError; end

    MAX = 10
    MIN_WIDTH = 600
    PREFIX = "provider-photos".freeze

    class << self
      # Raises Admin::BannerImage::Invalid (with a message) for a file that can't be used, Full past MAX.
      # Without a branch (an older app): the first open one's.
      def add!(provider, file, branch: nil)
        mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
        stored = nil
        provider.with_lock do
          branch ||= first_branch(provider)
          raise Full if of(provider, branch).count >= MAX

          stored = Admin::BannerImage.store!(file, mime, prefix: PREFIX)
          provider.photos.create!(branch: branch, image_key: stored[:key], image_mime: stored[:mime],
                                  position: (of(provider, branch).maximum(:position) || 0) + 1)
        end
      rescue StandardError
        Admin::BannerImage.delete(stored[:key]) if stored
        raise
      end

      def remove!(photo)
        photo.destroy!
        Admin::BannerImage.delete(photo.image_key)
      end

      # The cover is the branch's first one.
      def make_cover!(photo)
        photo.provider.with_lock do
          photo.update!(position: of(photo.provider, photo.branch).minimum(:position) - 1)
        end
      end

      # A branch's photos (the first open one's without a branch), cover first. The first open branch also has the
      # ones that name no branch.
      def of(provider, branch = nil)
        first = first_branch(provider)
        branch ||= first
        photos = provider.photos.ordered
        return photos.where(branch_id: nil) if branch.nil?

        photos.where(branch_id: branch.id == first&.id ? [ nil, branch.id ] : branch.id)
      end

      # { branch id => its photo ids, cover first }
      def ids_by_branch(provider)
        first = first_branch(provider)&.id
        provider.photos.ordered.pluck(:branch_id, :id).group_by { |branch_id, _| branch_id || first }.transform_values { |rows| rows.map(&:last) }
      end

      def first_branch(provider) = provider.branches.active.order(:created_at, :id).first
    end
  end
end
