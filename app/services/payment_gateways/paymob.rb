require "net/http"

module PaymentGateways
  # Paymob's refund API: POST {PAYMOB_BASE_URL}/api/acceptance/void_refund/refund with the original
  # transaction id and `amount_cents`, authorised by the account's secret key ("Token sk_...").
  # The only place Rails reads the Paymob settings. Never logs or returns the key.
  module Paymob
    REFUND_PATH = "/api/acceptance/void_refund/refund".freeze
    DEFAULT_BASE_URL = "https://accept.paymob.com".freeze
    TIMEOUT_SECONDS = 30

    def self.refund!(payment:, amount_piastres:)
      secret = ENV["PAYMOB_SECRET_KEY"].to_s.strip
      raise RefundError, "Paymob is not configured (PAYMOB_SECRET_KEY is missing)." if secret.empty?

      response = post(REFUND_PATH, { transaction_id: payment.provider_ref.to_s, amount_cents: amount_piastres }, secret)
      body = parse(response.body)
      code = response.code.to_i
      unless code.between?(200, 299)
        raise RefundError, message_from(body) || "Paymob refused the refund (HTTP #{code})."
      end
      unless body.is_a?(Hash) && body["success"] == true
        raise RefundError, message_from(body) || "Paymob did not confirm the refund."
      end

      { provider_ref: body["id"]&.to_s, details: body }
    end

    def self.post(path, payload, secret)
      uri = URI.join(ENV["PAYMOB_BASE_URL"].presence || DEFAULT_BASE_URL, path)
      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Token #{secret}"
      request["Content-Type"] = "application/json"
      request.body = payload.to_json
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                      open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS) { |http| http.request(request) }
    rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
      # A timeout may still have refunded on Paymob's side: the admin must look before retrying.
      raise RefundError, "Could not get an answer from Paymob (#{error.class.name.demodulize}). " \
                         "Check the Paymob dashboard before trying again."
    end

    def self.parse(body)
      JSON.parse(body.to_s)
    rescue JSON::ParserError
      nil
    end

    # Paymob puts its reason in `message` / `detail` (request errors) or `data.message` (a declined
    # transaction). Capped so a large answer can't flood the flash.
    def self.message_from(body)
      return nil unless body.is_a?(Hash)

      text = body["message"].presence || body["detail"].presence ||
             (body["data"].is_a?(Hash) && body["data"]["message"].presence)
      text.is_a?(String) ? text.truncate(300) : text&.to_s&.truncate(300)
    end

    private_class_method :post, :parse, :message_from
  end
end
