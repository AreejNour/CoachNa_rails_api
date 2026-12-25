module ProviderApp
  # A signed, 5-minute token naming one provider document (its id and its provider), for DocumentFilesController.
  module DocumentFileLink
    PURPOSE = "provider-document-file".freeze
    LIFETIME = 5.minutes

    module_function

    def token(doc)
      verifier.generate({ "d" => doc.id, "p" => doc.provider_id }, expires_in: LIFETIME, purpose: PURPOSE)
    end

    # The document the token names, or nil (expired, broken, or the document is gone).
    def document(token)
      data = verifier.verified(token.to_s, purpose: PURPOSE)
      data.is_a?(Hash) ? Document.find_by(id: data["d"], provider_id: data["p"]) : nil
    rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
      nil
    end

    def verifier = Rails.application.message_verifier(PURPOSE)
  end
end
