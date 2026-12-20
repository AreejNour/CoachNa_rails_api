module ProviderApp
  # A file for a sport document: a JPG, PNG, WebP or PDF up to 10 MB. Its bytes say what it is, never its name.
  class SportFileInputValidator
    MAX_BYTES = 10_000_000
    NAME_MAX = 200
    Input = Data.define(:file, :mime, :byte_size, :filename) do
      def pdf? = mime == "application/pdf"
    end

    def self.call!(file)
      invalid! unless file.respond_to?(:read) && file.respond_to?(:size) && file.size.between?(1, MAX_BYTES)

      head = file.read(16).to_s.b
      file.rewind
      mime = head.start_with?("%PDF-".b) ? "application/pdf" : Admin::BannerImage.sniff(head)
      invalid! unless mime
      Input.new(file: file, mime: mime, byte_size: file.size, filename: CoachApp::Input.clean_text(file.original_filename.to_s).strip.last(NAME_MAX).presence)
    end

    def self.invalid! = raise(ApiError.new(400, "invalid file"))
  end
end
