module Admin
  # Checks and stores a home banner or sport photo. The file's bytes decide its type (its name and declared
  # type can say anything), and its width and height are read from the image header, so no image
  # library is needed. Photos live in the storage shared with the Node API, which serves them.
  module BannerImage
    class Invalid < StandardError; end

    MAX_BYTES = 5_000_000
    MIN_WIDTH = 1200
    EXTENSIONS = { "image/jpeg" => ".jpg", "image/png" => ".png", "image/webp" => ".webp" }.freeze
    # JPEG frame headers that carry the image size (SOF0-SOF15, without DHT, JPG and DAC).
    JPEG_SOF = ((0xC0..0xCF).to_a - [ 0xC4, 0xC8, 0xCC ]).freeze

    # The photo's type, or Invalid with a message for the admin.
    def self.check!(file, min_width: MIN_WIDTH, landscape: true)
      raise Invalid, "Choose a photo first." unless file.respond_to?(:read) && file.respond_to?(:size)
      raise Invalid, "The photo is over 5 MB. Save it smaller and try again." if file.size > MAX_BYTES

      bytes = file.read.to_s.b
      file.rewind
      mime = sniff(bytes)
      raise Invalid, "The photo must be a JPG, PNG or WebP image." unless mime

      width, height = dimensions(bytes, mime)
      raise Invalid, "We couldn't read the photo's size. Try saving it again as JPG." unless width && height

      # A phone photo can be stored sideways with an EXIF note to turn it: check it as it shows.
      width, height = height, width if mime == "image/jpeg" && (5..8).cover?(jpeg_orientation(bytes))
      raise Invalid, "The photo must be at least #{min_width} px wide (this one is #{width} px)." if width < min_width
      raise Invalid, "The photo must be landscape: wider than it is tall." if landscape && width <= height

      mime
    end

    # From the first 12 bytes or more; nil for anything else.
    def self.sniff(bytes)
      if bytes.start_with?("\xFF\xD8\xFF".b) then "image/jpeg"
      elsif bytes.start_with?("\x89PNG\r\n\x1A\n".b) then "image/png"
      elsif bytes.byteslice(0, 4) == "RIFF".b && bytes.byteslice(8, 4) == "WEBP".b then "image/webp"
      end
    end

    # [width, height] from the image header, or nil when the header can't be read.
    def self.dimensions(bytes, mime)
      case mime
      when "image/png" then png_size(bytes)
      when "image/jpeg" then jpeg_size(bytes)
      when "image/webp" then webp_size(bytes)
      end
    end

    def self.store!(file, mime, prefix: "home-banners")
      key = "#{prefix}/#{SecureRandom.uuid}#{EXTENSIONS.fetch(mime)}"
      Storage.current.put(key, file.read, mime_type: mime)
      file.rewind
      { key: key, mime: mime }
    end

    # Best effort: a file left behind is only wasted space.
    def self.delete(key)
      Storage.current.delete(key) if key.present?
    rescue StandardError => error
      Rails.logger.warn("photo #{key} not deleted: #{error.message}")
    end

    def self.png_size(bytes)
      return nil unless bytes.bytesize >= 24 && bytes.byteslice(12, 4) == "IHDR".b

      bytes.byteslice(16, 8).unpack("NN")
    end

    def self.jpeg_size(bytes)
      i = 2
      while i + 4 <= bytes.bytesize
        return nil unless bytes.getbyte(i) == 0xFF

        marker = bytes.getbyte(i + 1)
        if marker == 0xFF # fill byte
          i += 1
          next
        end
        if marker == 0x01 || (0xD0..0xD9).cover?(marker) # markers with no length
          i += 2
          next
        end
        length = bytes.byteslice(i + 2, 2).unpack1("n")
        if JPEG_SOF.include?(marker)
          return nil if i + 9 > bytes.bytesize

          height, width = bytes.byteslice(i + 5, 4).unpack("nn")
          return [ width, height ]
        end
        i += 2 + length
      end
      nil
    end

    # The EXIF Orientation (1-8) of a JPEG, or nil. Only IFD0 of the first APP1 "Exif" segment.
    def self.jpeg_orientation(bytes)
      i = 2
      while i + 4 <= bytes.bytesize && bytes.getbyte(i) == 0xFF
        marker = bytes.getbyte(i + 1)
        break if marker == 0xDA || JPEG_SOF.include?(marker) # image data or frame: no EXIF before it

        length = bytes.byteslice(i + 2, 2).unpack1("n")
        return exif_orientation(bytes.byteslice(i + 4, length - 2).to_s) if marker == 0xE1 && bytes.byteslice(i + 4, 6) == "Exif\x00\x00".b

        i += 2 + length
      end
      nil
    end

    def self.exif_orientation(segment)
      tiff = segment.byteslice(6..).to_s
      return nil if tiff.bytesize < 8

      big = tiff.byteslice(0, 2) == "MM".b
      return nil unless big || tiff.byteslice(0, 2) == "II".b

      u16 = ->(at) { (s = tiff.byteslice(at, 2)) && s.bytesize == 2 ? s.unpack1(big ? "n" : "v") : nil }
      u32 = ->(at) { (s = tiff.byteslice(at, 4)) && s.bytesize == 4 ? s.unpack1(big ? "N" : "V") : nil }
      ifd = u32.(4)
      count = ifd && u16.(ifd)
      return nil unless count

      count.times do |n|
        entry = ifd + 2 + (n * 12)
        tag = u16.(entry)
        return nil unless tag
        return u16.(entry + 8) if tag == 0x0112
      end
      nil
    end

    def self.webp_size(bytes)
      return nil if bytes.bytesize < 30

      case bytes.byteslice(12, 4)
      when "VP8X"
        w = bytes.byteslice(24, 3).ljust(4, "\x00".b).unpack1("V")
        h = bytes.byteslice(27, 3).ljust(4, "\x00".b).unpack1("V")
        [ w + 1, h + 1 ]
      when "VP8 "
        w, h = bytes.byteslice(26, 4).unpack("vv")
        [ w & 0x3FFF, h & 0x3FFF ]
      when "VP8L"
        b0, b1, b2, b3 = bytes.byteslice(21, 4).bytes
        [ 1 + (b0 | ((b1 & 0x3F) << 8)), 1 + ((b1 >> 6) | (b2 << 2) | ((b3 & 0x0F) << 10)) ]
      end
    end
    private_class_method :png_size, :jpeg_size, :webp_size, :jpeg_orientation, :exif_orientation
  end
end
