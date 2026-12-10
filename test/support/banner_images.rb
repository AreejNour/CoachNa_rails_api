# Tiny image files with real headers, for home banner upload tests. Only the bytes that
# Admin::BannerImage reads (signature + dimensions) are real; the rest is padding.
module BannerImages
  module_function

  def png(width, height)
    "\x89PNG\r\n\x1A\n".b + [ 13 ].pack("N") + "IHDR".b + [ width, height ].pack("NN") + "\x08\x02\x00\x00\x00".b + ("\x00" * 4).b
  end

  # A JPEG whose first frame header (SOF0) comes after an APP0 segment, as in real files.
  # With `orientation:`, an EXIF (APP1) segment carrying that Orientation tag comes first.
  def jpeg(width, height, orientation: nil)
    app0 = "\xFF\xE0".b + [ 16 ].pack("n") + "JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00".b
    sof0 = "\xFF\xC0".b + [ 17, 8, height, width, 3 ].pack("nCnnC") + ("\x01\x22\x00" * 3).b
    "\xFF\xD8".b + (orientation ? exif(orientation) : app0) + sof0 + "\xFF\xD9".b
  end

  # Big-endian TIFF with one IFD0 entry: tag 0x0112 (Orientation), SHORT, count 1.
  def exif(orientation)
    tiff = "MM".b + [ 42, 8 ].pack("nN") + [ 1 ].pack("n") + [ 0x0112, 3, 1, orientation, 0 ].pack("nnNnn") + [ 0 ].pack("N")
    body = "Exif\x00\x00".b + tiff
    "\xFF\xE1".b + [ body.bytesize + 2 ].pack("n") + body
  end

  def webp(width, height)
    vp8x = "VP8X".b + [ 10 ].pack("V") + "\x00\x00\x00\x00".b +
           [ width - 1 ].pack("V")[0, 3] + [ height - 1 ].pack("V")[0, 3]
    "RIFF".b + [ 4 + vp8x.bytesize ].pack("V") + "WEBP".b + vp8x
  end

  def upload(bytes, type: "image/jpeg", name: "photo.jpg")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, true, original_filename: name)
  end
end
