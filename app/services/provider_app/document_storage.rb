module ProviderApp
  # Self-contained disk storage for provider verification documents.
  # Saves under Rails.root/storage/documents/<provider_id>/<uuid>_<sanitized_name>.
  # This is intentionally separate from the Node-shared coach Storage facade; provider
  # verification docs are admin-only and never served through the shared CDN path.
  module DocumentStorage
    # Returns the absolute path of the storage root for provider documents.
    def self.root
      Rails.root.join("storage", "documents").to_s
    end

    # Returns true only when +path+ resolves to a location inside the storage root.
    # Uses File.expand_path to defeat traversal tricks such as "../../../etc/hosts".
    def self.under_root?(path)
      return false if path.nil?
      File.expand_path(path).start_with?(File.expand_path(root) + File::SEPARATOR)
    end

    # Saves the uploaded file under storage/documents/<provider_id>/<uuid>_<filename>.
    # Returns a hash with :path, :original_filename, :content_type, :byte_size.
    def self.save(provider, uploaded)
      dir = Rails.root.join("storage", "documents", provider.id.to_s)
      FileUtils.mkdir_p(dir)

      safe_name = sanitize_filename(uploaded.original_filename)
      filename  = "#{SecureRandom.uuid}_#{safe_name}"
      path      = dir.join(filename).to_s

      File.binwrite(path, uploaded.read)

      {
        path:              path,
        original_filename: uploaded.original_filename,
        content_type:      uploaded.content_type,
        byte_size:         uploaded.size
      }
    end

    # Deletes a stored file if it exists on disk.
    def self.delete(path)
      File.delete(path) if path && File.exist?(path)
    end

    private_class_method def self.sanitize_filename(name)
      result = File.basename(name.to_s).gsub(/[^a-zA-Z0-9._-]/, "_")
      result.empty? ? "file" : result
    end
  end
end
