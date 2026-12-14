# frozen_string_literal: true

require "uri"

module Nfe
  module Http
    # Immutable value object describing a single outbound HTTP request.
    #
    # A +Request+ is transport-agnostic: it carries everything a transport needs
    # to perform one HTTP call, including its own +base_url+ (enabling multi-host
    # routing) and optional per-call timeout overrides. Headers, query, and body
    # are supplied verbatim; the transport is responsible for wire encoding.
    #
    #   request = Nfe::Http::Request.new(
    #     method: "GET",
    #     base_url: "https://api.nfse.io",
    #     path: "/v2/companies/abc/productinvoices",
    #     query: { environment: "Production", limit: 50 }
    #   )
    #   request.url # => ".../productinvoices?environment=Production&limit=50"
    #
    # The +method+ member intentionally exposes the HTTP verb as +request.method+;
    # it shadows +Object#method+, which the value object never relies on.
    class Request < Data.define(
      :method, :base_url, :path, :headers, :query, :body,
      :open_timeout, :read_timeout, :idempotency_key
    )
      # @param method [String] HTTP method (e.g. "GET", "POST").
      # @param base_url [String] origin + optional prefix (e.g. "https://api.nfse.io").
      # @param path [String] request path (e.g. "/v2/companies").
      # @param headers [Hash] request headers, sent verbatim by the transport.
      # @param query [Hash] query parameters; array values become repeated keys.
      # @param body [String, nil] raw request body, or nil.
      # @param open_timeout [Numeric, nil] per-call connect timeout override.
      # @param read_timeout [Numeric, nil] per-call read timeout override.
      # @param idempotency_key [String, nil] informational only. {Nfe::Client}
      #   sends it as the +Idempotency-Key+ header, and transports send only
      #   +headers+. The NFE.io API ignores the header today, and the key does
      #   not change whether a request is retried.
      def initialize(method:, base_url:, path:, headers: {}, query: {}, body: nil,
                     open_timeout: nil, read_timeout: nil, idempotency_key: nil)
        super
      end

      # Composes the final URL from +base_url+, +path+, and the URL-encoded +query+.
      #
      # A trailing slash on +base_url+ is stripped. When +query+ is non-empty the
      # encoded form is appended with "?" (or "&" when +path+ already contains a
      # "?"). Array query values are emitted as repeated keys.
      #
      # @return [String]
      def url
        base = base_url.chomp("/") + path
        return base if query.nil? || query.empty?

        separator = base.include?("?") ? "&" : "?"
        "#{base}#{separator}#{URI.encode_www_form(query)}"
      end

      # Whether this request is safe to retry after any transient failure.
      #
      # Depends only on the HTTP method. The +idempotency_key+ plays no part,
      # because the NFE.io API does not deduplicate on it. A non-idempotent
      # request (+POST+) is retried only when its connection never opened; see
      # {RetryingTransport}.
      #
      # @return [Boolean] true for GET/HEAD/PUT/DELETE (case-insensitive), false
      #   for POST and any other method.
      def idempotent?
        %w[GET HEAD PUT DELETE].include?(method.to_s.upcase)
      end
    end
  end
end
