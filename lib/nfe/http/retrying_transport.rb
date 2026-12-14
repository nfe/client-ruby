# frozen_string_literal: true

module Nfe
  module Http
    # Transport decorator that retries transient failures. Wraps any +inner+
    # transport (any object responding to +call(request)+) and applies a
    # {RetryPolicy}.
    #
    # What is retried depends on the HTTP method ({Request#idempotent?}) and,
    # for network errors, on {Nfe::ApiConnectionError#phase}:
    #
    #   Method                   429   5xx   :not_established   :maybe_sent
    #   GET, HEAD, PUT, DELETE   yes   yes   yes                yes
    #   POST (with or no key)    no    no    yes                no
    #
    # A +POST+ is re-sent only when its connection never opened, so an invoice
    # the API may have created is never re-issued automatically. The
    # +idempotency_key+ does not change the rule: the NFE.io API ignores the
    # +Idempotency-Key+ header today. A network error without an explicit
    # phase counts as +:maybe_sent+. HTTP 4xx other than 429 is never retried,
    # and every retry stays within the policy's +max_retries+.
    #
    # An integer +Retry-After+ header (seconds) overrides the computed backoff,
    # clamped to the policy's +max_delay+.
    #
    # When a duck-typed +logger+ (responding to +info+/+warn+/+error+) is
    # supplied, the decorator logs request start (+info+), retries (+warn+), and
    # final failures (+error+), with the failure phase of a network error.
    # Sensitive headers are redacted via {Redactor.headers}, and request and
    # response BODIES are never logged. Every log call is wrapped in
    # +rescue StandardError+ so logging can never break the request.
    class RetryingTransport
      # @param inner    [#call] the wrapped transport
      # @param policy   [RetryPolicy] backoff policy
      # @param sleep_fn [#call] injectable sleep, called with seconds
      # @param logger   [#info, #warn, #error, nil] optional duck-typed logger
      def initialize(inner:, policy: RetryPolicy.default, sleep_fn: ->(seconds) { Kernel.sleep(seconds) }, logger: nil)
        @inner = inner
        @policy = policy
        @sleep_fn = sleep_fn
        @logger = logger
      end

      # Execute +request+ through the inner transport, retrying the transient
      # failures the rule above allows. Returns an {Nfe::Http::Response}; on a
      # non-retryable network failure (or after exhausting retries) re-raises
      # the last {Nfe::ApiConnectionError}, with its phase unchanged.
      def call(request)
        log_start(request)
        attempt = 0

        loop do
          begin
            response = @inner.call(request)
          rescue Nfe::ApiConnectionError => e
            attempt += 1
            unless retry_error_again?(attempt, request, e)
              log_final_error(request, error: e)
              raise
            end
            delay = @policy.delay_for(attempt)
            log_retry(request, attempt: attempt, delay: delay, error: e)
            @sleep_fn.call(delay)
            next
          end

          unless retryable_status?(response.status) && retry_again?(attempt + 1, request)
            log_final_error(request, response: response) unless response.success?
            return response
          end

          attempt += 1
          delay = delay_for_response(attempt, response)
          log_retry(request, attempt: attempt, delay: delay, status: response.status)
          @sleep_fn.call(delay)
        end
      end

      # True for statuses that warrant a retry: 429 and 5xx.
      def retryable_status?(status)
        status == 429 || (500..599).cover?(status)
      end

      private

      # A status retry +attempt+ (1-based retry index) is permitted when it does
      # not exceed the configured maximum and the request is idempotent.
      def retry_again?(attempt, request)
        attempt <= @policy.max_retries && request.idempotent?
      end

      # A network-error retry +attempt+ is permitted within the configured
      # maximum when the request is idempotent, or when the failure proves the
      # request never left the client (+:not_established+).
      def retry_error_again?(attempt, request, error)
        attempt <= @policy.max_retries &&
          (request.idempotent? || error.phase == :not_established)
      end

      # Honor an integer +Retry-After+ (seconds), clamped to +max_delay+;
      # otherwise fall back to the policy backoff.
      def delay_for_response(attempt, response)
        retry_after = parse_retry_after(response)
        return [retry_after.to_f, @policy.max_delay].min if retry_after

        @policy.delay_for(attempt)
      end

      def parse_retry_after(response)
        raw = response.header("retry-after")
        return nil if raw.nil?
        return nil unless raw.to_s.match?(/\A\d+\z/)

        raw.to_i
      end

      def log_start(request)
        return unless @logger

        safe_log do
          @logger.info("nfe-io request: #{request.method.to_s.upcase} #{request.url} " \
                       "headers=#{Redactor.headers(request.headers).inspect}")
        end
      end

      def log_retry(request, attempt:, delay:, status: nil, error: nil)
        return unless @logger

        reason = error ? error_detail(error) : "status=#{status}"
        safe_log do
          @logger.warn("nfe-io retry ##{attempt} in #{delay}s: " \
                       "#{request.method.to_s.upcase} #{request.url} #{reason}")
        end
      end

      # The final-failure line carries only the method, URL, status (or error
      # class and phase) and request id -- never the response body, which can
      # echo a CNPJ or CPF.
      def log_final_error(request, response: nil, error: nil)
        return unless @logger

        detail = if error
                   error_detail(error)
                 elsif response
                   status_detail(response)
                 else
                   "unknown failure"
                 end
        safe_log do
          @logger.error("nfe-io request failed: #{request.method.to_s.upcase} #{request.url} #{detail}")
        end
      end

      def error_detail(error)
        "error=#{error.class} phase=#{error.phase}"
      end

      def status_detail(response)
        request_id = Nfe::ErrorFactory.request_id(response)
        request_id ? "status=#{response.status} request_id=#{request_id}" : "status=#{response.status}"
      end

      # Logging must never break the request.
      def safe_log
        yield
      rescue StandardError
        nil
      end
    end
  end
end
