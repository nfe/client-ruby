# frozen_string_literal: true

module Nfe
  # Base class for every error the SDK raises.
  #
  # All SDK errors derive from {Nfe::Error}, so consumer code can catch the
  # whole family with a single +rescue Nfe::Error+. Errors derived from an HTTP
  # response carry the response context (+status_code+, +request_id+,
  # +error_code+, +response_body+, +response_headers+) for diagnostics.
  #
  # {#to_h} returns a logging-safe Hash that deliberately omits the raw
  # response body and headers, which may carry secrets or PII.
  class Error < StandardError
    # @return [Integer, nil] HTTP status code, when derived from a response.
    attr_reader :status_code
    # @return [String, nil] server-supplied request/correlation id.
    attr_reader :request_id
    # @return [String, nil] machine-readable error code from the body.
    attr_reader :error_code
    # @return [String, nil] raw response body, for programmatic inspection.
    attr_reader :response_body
    # @return [Hash] response headers (lowercase keys).
    attr_reader :response_headers

    # @param message [String, nil] human-readable message.
    # @param status_code [Integer, nil]
    # @param request_id [String, nil]
    # @param error_code [String, nil]
    # @param response_body [String, nil]
    # @param response_headers [Hash]
    def initialize(message = nil, status_code: nil, request_id: nil,
                   error_code: nil, response_body: nil, response_headers: {})
      super(message)
      @status_code = status_code
      @request_id = request_id
      @error_code = error_code
      @response_body = response_body
      @response_headers = response_headers || {}
    end

    # Logging-safe representation. Never includes raw headers or body, which
    # could leak the API key, certificate password, or PII.
    #
    # @return [Hash]
    def to_h
      {
        type: self.class.name,
        message: message,
        status_code: status_code,
        request_id: request_id,
        error_code: error_code
      }
    end
  end

  # HTTP 401 — the API key is missing or invalid.
  class AuthenticationError < Error; end

  # HTTP 403 — the API key is valid but not authorized for the resource.
  class AuthorizationError < Error; end

  # HTTP 400/422 — the request was malformed or failed validation.
  class InvalidRequestError < Error; end

  # HTTP 404 — the requested resource does not exist.
  class NotFoundError < Error; end

  # HTTP 409 — the request conflicts with the current resource state.
  class ConflictError < Error; end

  # HTTP 429 — too many requests. Carries the optional +retry_after+ hint.
  class RateLimitError < Error
    # @return [Integer, nil] seconds to wait before retrying, when advertised.
    attr_reader :retry_after

    # @param retry_after [Integer, nil] from the +Retry-After+ header.
    def initialize(message = nil, retry_after: nil, **)
      super(message, **)
      @retry_after = retry_after
    end
  end

  # HTTP 5xx — the API failed to process the request.
  class ServerError < Error; end

  # A network-level failure (DNS, connection refused, TLS, reset). Raised
  # instead of returning a response, since no HTTP exchange completed.
  #
  # {#phase} tells whether the request may have reached the server:
  #
  # * +:not_established+ — the request was provably never written to the
  #   network: name resolution failure, refused or unreachable connection,
  #   connect timeout, TLS handshake failure, or a proxy that refused the
  #   +CONNECT+ tunnel, while a new connection was being opened. Re-sending is
  #   safe.
  # * +:maybe_sent+ — the request may have reached the server: write or read
  #   timeout, connection reset, unexpected EOF, malformed response, or any
  #   failure the transport cannot place. Before re-sending a +POST+ (such as
  #   an invoice emission), check whether the API processed it.
  #
  # An error built without +phase:+ is +:maybe_sent+, the safe default: the
  # SDK never re-sends a +POST+ on it.
  class ApiConnectionError < Error
    # The failure phases, in the vocabulary of the NFE.io Python SDK.
    PHASES = %i[not_established maybe_sent].freeze

    # @return [Symbol] +:not_established+ or +:maybe_sent+.
    attr_reader :phase

    # @param message [String, nil] human-readable message.
    # @param phase [Symbol] +:not_established+ or +:maybe_sent+ (default).
    # @raise [ArgumentError] when +phase+ is not one of {PHASES}.
    def initialize(message = nil, phase: :maybe_sent, **)
      raise ArgumentError, "unknown phase: #{phase.inspect}" unless PHASES.include?(phase)

      super(message, **)
      @phase = phase
    end

    # Logging-safe representation, including the failure phase.
    #
    # @return [Hash]
    def to_h = super.merge(phase: phase)
  end

  # A connection that timed out. A subclass of {ApiConnectionError} so a
  # +rescue Nfe::ApiConnectionError+ also catches timeouts. It carries the same
  # {ApiConnectionError#phase}: a connect timeout is +:not_established+, a read
  # timeout is +:maybe_sent+.
  class TimeoutError < ApiConnectionError; end

  # Raised when a webhook signature fails verification.
  class SignatureVerificationError < Error; end

  # Raised when the SDK is misconfigured: a required API key is missing for a
  # family, or an invalid +environment+ was supplied. Raised client-side,
  # before any HTTP request is issued.
  class ConfigurationError < Error; end

  # Raised when an asynchronous (202) invoice response violates the expected
  # protocol — e.g., a 202 without a +Location+ header, or an +invoice_id+ that
  # cannot be extracted from it.
  class InvoiceProcessingError < Error; end
end
