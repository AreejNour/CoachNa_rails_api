# Writes a small notification request to the outbox; the Node worker builds and sends it.
# The contract (config/notification_types.json) is exported from Node's catalog and read once.
# Key rule: callers pass the keys of `refs` and `facts` exactly as the contract names them
# (camelCase, as in the payload). Nothing is converted, so what is checked is what is sent.
module Notify
  class Invalid < ArgumentError; end

  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  ISO_TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z\z/ # zod 3 default datetime(): UTC "Z" only

  class << self
    attr_writer :contract # tests only: a Hash, or a path to a contract file

    def contract
      @contract = JSON.parse(File.read(@contract)) if @contract.is_a?(String)
      @contract ||= JSON.parse(File.read(Rails.root.join("config/notification_types.json")))
    end

    # `known_to` (A2): gym-user ids who already know about this notice (the one who acted, the owner when they get a summary
    # of their own). Node does not send the owner a copy forwarded for a coach without app access when the owner is one of them.
    def call!(type:, channels:, to:, refs:, facts: {}, from: nil, known_to: nil)
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "notify", payload: payload(type:, channels:, to:, refs:, facts:, from:, known_to:))
    end

    # One insert for all; created_at is the transaction's now() plus k microseconds, so order is kept.
    def many!(requests)
      return [] if requests.empty?

      now = ActiveRecord::Base.lease_connection.select_value("SELECT now()")
      now = Time.zone.parse(now) if now.is_a?(String)
      rows = rows(requests, at: now)
      CoachApp::Outbox.save_all!(notifications: [], messages: rows)
      rows.pluck(:id)
    end

    # The rows of requests written together, each a microsecond after the one before (so they keep their order), with the
    # staff told about the same thing knowing each other (with_staff_known). For writers that save in bulk themselves.
    def rows(requests, at:)
      with_staff_known(requests).each_with_index.map { |request, k| row(**request, at: at + Rational(k, 1_000_000)) }
    end

    def row(type:, channels:, to:, refs:, at:, facts: {}, from: nil, known_to: nil)
      { id: SecureRandom.uuid, kind: "notify", payload: payload(type:, channels:, to:, refs:, facts:, from:, known_to:), created_at: at }
    end

    # The refs that name the one thing a staff notice is about, as Node's SAME_THING_REFS. A broad id shared by unrelated
    # notices (a client, a place) is not one (review M2).
    SAME_THING_REFS = %i[slotId bookingId requestId paymentId messageId].freeze

    # A2, as Node's withStaffKnown: staff requests written together that name the same thing (SAME_THING_REFS) know each other,
    # so each one's `known_to` gains the other staff told. Requests that gain nothing are returned as they were.
    def with_staff_known(requests)
      staff = requests.select { _1[:to][:type] == "provider" }
      return requests if staff.size < 2

      requests.map do |request|
        next request unless request[:to][:type] == "provider"

        mine = same_thing(request[:refs])
        others = staff.filter_map { |o| o[:to][:id] if o[:to][:id] != request[:to][:id] && same_thing(o[:refs]).intersect?(mine) }
        known = (Array(request[:known_to]) + others).uniq
        known.size == Array(request[:known_to]).size ? request : request.merge(known_to: known)
      end
    end

    def check!(request)
      request = request.deep_symbolize_keys
      spec = contract[request[:type]] or invalid!("unknown type #{request[:type].inspect}")
      channels = request[:channels]
      invalid!("channels must be a non-empty list") unless channels.is_a?(Array) && channels.any?
      invalid!("channels repeat") unless channels.uniq.size == channels.size
      invalid!("channel not allowed") unless (channels - spec["channels"]).empty?
      recipient!(request[:to], spec["to"], "to")
      if request[:from]
        invalid!("#{request[:type]} takes no from") unless spec["from"]
        recipient!(request[:from], spec["from"], "from")
      end
      fields(spec["refs"], request[:refs], "refs")
      fields(spec["facts"], request[:facts], "facts")
    end

    private

    def payload(type:, channels:, to:, refs:, facts:, from:, known_to: nil)
      request = { type:, channels:, to:, refs:, facts: }
      check!(request)
      known!(known_to)
      { v: 1, type:, channels:, to:, **(from ? { from: } : {}), refs:, facts:, **(known_to.present? ? { knownTo: known_to } : {}) }.deep_stringify_keys
    end

    def same_thing(refs) = SAME_THING_REFS.filter_map { |key| "#{key}:#{refs[key]}" if refs[key] }

    # As Node's requestShape: a list of at most 100 ids.
    def known!(ids)
      return if ids.nil?

      invalid!("knownTo must be a list of up to 100 ids") unless ids.is_a?(Array) && ids.size <= 100 && ids.all? { _1.to_s.match?(UUID) }
    end

    def recipient!(who, allowed, name)
      invalid!("#{name} must have exactly type and id") unless who.is_a?(Hash) && who.keys.sort == %i[id type]
      invalid!("#{name}.type not allowed") unless allowed.include?(who[:type])
      invalid!("#{name}.id is not a uuid") unless who[:id].to_s.match?(UUID)
    end

    def invalid!(message) = raise(Invalid, message)

    def fields(specs, given, path)
      invalid!("#{path} must be a hash") unless given.is_a?(Hash)
      given = given.stringify_keys
      extra = given.keys - specs.keys
      invalid!("#{path}: unexpected #{extra.join(', ')}") if extra.any?
      specs.each do |key, spec|
        if given.key?(key) then value!(spec, given[key], "#{path}.#{key}")
        elsif !spec["optional"] then invalid!("#{path}.#{key} is missing")
        end
      end
    end

    def value!(spec, value, path)
      return if value.nil? && spec["nullable"] # A4: e.g. no coach chosen yet

      ok = case spec["type"]
      when "uuid" then value.is_a?(String) && value.match?(UUID)
      when "string" then value.is_a?(String) && length_ok?(spec, units(value))
      when "integer" then value.is_a?(Integer)
      when "number" then value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      when "boolean" then [ true, false ].include?(value)
      when "iso_time" then value.is_a?(String) && value.match?(ISO_TIME) && real_time?(value)
      when "enum" then spec["values"].include?(value)
      when "object" then value.is_a?(Hash) && (fields(spec["fields"], value, path) || true)
      when "array" then value.is_a?(Array) && length_ok?(spec, value.size) && (value.each_with_index { |item, i| value!(spec["items"], item, "#{path}[#{i}]") } || true)
      end
      invalid!("#{path} is not a valid #{spec['type']}") unless ok
    end

    # zod counts UTF-16 code units, so an emoji is 2.
    def units(string) = string.encode("UTF-16LE").bytesize / 2

    # A real calendar date and clock time (Feb 30 and hour 25 are refused, as by zod's regex).
    def real_time?(string)
      y, mo, d, h, mi, sec = string.scan(/\d+/).first(6).map(&:to_i)
      Date.valid_date?(y, mo, d) && h < 24 && mi < 60 && sec < 60
    end

    def length_ok?(spec, size) = size >= (spec["min"] || 0) && size <= (spec["max"] || Float::INFINITY)
  end
end
