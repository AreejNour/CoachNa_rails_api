module ProviderApp
  module DocumentJson
    def self.call(doc)
      {
        id:               doc.id,
        kind:             doc.kind,
        name:             doc.name,
        issuer:           doc.issuer,
        status:           doc.status,
        rejectionReason:  doc.rejection_reason,
        originalFilename: doc.original_filename,
        contentType:      doc.content_type,
        byteSize:         doc.byte_size,
        createdAt:        doc.created_at&.iso8601
      }
    end
  end
end
