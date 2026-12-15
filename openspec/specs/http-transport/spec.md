# http-transport Specification

## Purpose
TBD - created by archiving change add-http-transport. Update Purpose after archive.

## Requirements

### Requirement: Transport abstraction
The SDK SHALL define a transport contract `Nfe::Http::Transport` exposing a single method `call(request) -> response`, allowing the HTTP transport implementation to be substituted (default `Net::HTTP`, PSR-3-style logging decorator, or an in-memory fake) without touching resource code. Any object responding to `call(Nfe::Http::Request)` and returning an `Nfe::Http::Response` SHALL be a valid transport (duck typing).

#### Scenario: Substituting the transport for tests
- **WHEN** a test constructs the SDK with a fake object whose `call` returns queued `Nfe::Http::Response` instances
- **THEN** all HTTP requests SHALL be routed through that fake without reaching the network

#### Scenario: Transport returns HTTP errors as responses, not exceptions
- **WHEN** a transport receives an HTTP 404 or HTTP 500 from the wire
- **THEN** it SHALL return an `Nfe::Http::Response` carrying that status code, and SHALL NOT raise — so the retry decorator and `Nfe::ErrorFactory` can act on the status

### Requirement: Default zero-dependency Net::HTTP transport
The SDK SHALL ship `Nfe::Http::NetHttp` as the default transport, implemented using only the Ruby standard library (`net/http`, `uri`, `openssl`, `zlib`, `stringio`). It SHALL NOT require any external gem. Idempotent requests (`GET`, `HEAD`, `PUT`, `DELETE`) SHALL reuse persistent per-origin connections. A non-idempotent request (`POST`) SHALL be sent on a new connection opened for that request alone; the transport SHALL close that connection after the exchange and SHALL NOT return it to the pool. This lets the transport tell a failure that happened before the request could be written from one that happened after.

#### Scenario: Using the SDK without any HTTP gem installed
- **WHEN** a consumer installs `nfe-io` and uses the client without configuring a transport
- **THEN** the SDK SHALL use `Nfe::Http::NetHttp` and perform HTTP requests successfully against the network

#### Scenario: TLS verification is enforced by default
- **WHEN** `Nfe::Http::NetHttp` sends a request to an `https` base URL
- **THEN** it SHALL enable TLS with `OpenSSL::SSL::VERIFY_PEER` and SHALL NOT disable certificate verification

#### Scenario: Persistent connection reuse per origin
- **WHEN** two consecutive idempotent requests (for example two `GET`s) target the same `host:port`
- **THEN** the transport SHALL reuse a single persistent `Net::HTTP` connection (keep-alive) for that origin rather than opening a new TCP/TLS connection each time

#### Scenario: POST uses a dedicated connection
- **WHEN** a `GET` and then two `POST` requests target the same `host:port`
- **THEN** neither `POST` SHALL use the pooled connection of the `GET`
- **AND** each `POST` SHALL use its own new TCP/TLS connection, which the transport SHALL close after the response

### Requirement: Request value object
The SDK SHALL define `Nfe::Http::Request` as an immutable value object (`Data.define`) carrying `method`, `base_url`, `path`, `headers`, `query`, `body`, `open_timeout`, `read_timeout`, and `idempotency_key`. It SHALL expose `#url` composing the final URL from `base_url`, `path`, and the URL-encoded `query`, and `#idempotent?` returning true for `GET`/`HEAD`/`PUT`/`DELETE` (case-insensitive) and false for any other method. The `idempotency_key` SHALL NOT affect `#idempotent?`.

#### Scenario: URL composition with query
- **WHEN** a `Request` has `base_url: "https://api.nfse.io"`, `path: "/v2/companies/abc/productinvoices"`, and `query: { environment: "Production", limit: 50 }`
- **THEN** `#url` SHALL return `https://api.nfse.io/v2/companies/abc/productinvoices?environment=Production&limit=50`

#### Scenario: Idempotency classification
- **WHEN** `#idempotent?` is called on a `GET`, `HEAD`, `PUT`, or `DELETE` request
- **THEN** it SHALL return `true`

#### Scenario: POST is never idempotent, with or without a key
- **WHEN** `#idempotent?` is called on a `POST` request, with `idempotency_key: nil` or with a non-nil `idempotency_key`
- **THEN** it SHALL return `false`

### Requirement: Response value object
The SDK SHALL define `Nfe::Http::Response` as an immutable value object (`Data.define`) carrying `status` (Integer), `headers` (Hash with lowercase string keys), and `body` (a binary-safe `ASCII-8BIT` String). It SHALL expose `#header(name)` (case-insensitive lookup), `#success?` (true for 2xx), and `#location` (the `Location` header or nil).

#### Scenario: Case-insensitive header lookup
- **WHEN** a server returns a `Location:` header in any letter casing
- **THEN** `#header("Location")`, `#header("location")`, and `#location` SHALL all return the same value

#### Scenario: Body is binary-safe
- **WHEN** the response body contains raw PDF or ZIP bytes
- **THEN** `body` SHALL be a String with `ASCII-8BIT` encoding, preserving every byte without transcoding

### Requirement: Multi-base-URL routing
The SDK SHALL allow each `Nfe::Http::Request` to specify its `base_url` independently, so resources targeting different NFE.io hosts (`api.nfe.io`, `api.nfse.io`, `address.api.nfe.io/v2`, `nfe.api.nfe.io`, `legalentity.api.nfe.io`, `naturalperson.api.nfe.io`) work uniformly through the same transport. The transport SHALL NOT hard-code any host. The host map itself is owned by `Nfe::Configuration` (defined in change `add-client-core`); this capability only requires that the transport honors the `base_url` it receives.

#### Scenario: A resource targets a non-default host
- **WHEN** a resource constructs `Nfe::Http::Request.new(method: "GET", base_url: "https://api.nfse.io", path: "/v2/...")`
- **THEN** the transport SHALL send the request to `api.nfse.io` regardless of any global default base URL

### Requirement: gzip transport encoding
The transport SHALL request `Accept-Encoding: gzip` (unless the caller already set an `Accept-Encoding` header) and SHALL transparently decompress a `Content-Encoding: gzip` response body before returning it, removing the `content-encoding` header from the resulting `Response`.

#### Scenario: Compressed JSON response
- **WHEN** the server returns a body with `Content-Encoding: gzip`
- **THEN** the `Response#body` SHALL contain the decompressed bytes and `Response#header("content-encoding")` SHALL be nil

#### Scenario: Content-Length reflects the decompressed body
- **WHEN** a `Content-Encoding: gzip` body is inflated
- **THEN** the transport SHALL drop or recompute the `content-length` header so it does not advertise the now-stale compressed byte count

#### Scenario: Malformed gzip falls back to raw bytes
- **WHEN** the server claims `Content-Encoding: gzip` but the body cannot be inflated
- **THEN** the transport SHALL return the raw body unchanged and SHALL log a warning if a logger is configured, without raising

### Requirement: Retry policy with exponential backoff and jitter
The SDK SHALL provide `Nfe::Http::RetryPolicy` (`Data.define`) with configurable `max_retries` (default 3), `base_delay` (default 1.0s), `max_delay` (default 30.0s), and `jitter` (default 0.3 = ±30%), plus factories `.default` and `.none`. `#delay_for(attempt)` SHALL compute `min(max_delay, base_delay * 2^(attempt-1))` and apply symmetric jitter, capped at `max_delay`.

#### Scenario: Backoff is capped
- **WHEN** `#delay_for` is called for an attempt large enough that the exponential term exceeds `max_delay`
- **THEN** the returned delay SHALL NOT exceed `max_delay`

#### Scenario: Jitter bounds
- **WHEN** `#delay_for(attempt)` is called repeatedly with `jitter: 0.3`
- **THEN** every returned value SHALL fall within `[base * 0.7, base * 1.3]` (clamped to `max_delay`), where `base = min(max_delay, base_delay * 2^(attempt-1))`

#### Scenario: No-retry policy
- **WHEN** the policy is `RetryPolicy.none`
- **THEN** `max_retries` SHALL be 0 and the retrying transport SHALL make exactly one HTTP attempt

### Requirement: Retrying transport for transient failures, by method and failure phase
The SDK SHALL provide `Nfe::Http::RetryingTransport`, a decorator wrapping any transport with a `RetryPolicy` and an injectable sleep function. For an idempotent request (per `Request#idempotent?`) it SHALL retry on HTTP 429, HTTP 500–599, and network errors (`Nfe::ApiConnectionError`, including `Nfe::TimeoutError`). For a non-idempotent request (`POST`) it SHALL retry ONLY a network error whose `phase` is `:not_established`. It SHALL NOT retry a `POST` on HTTP 429, on HTTP 500–599, or on a network error whose `phase` is `:maybe_sent`, whatever the `idempotency_key`. It SHALL NOT retry HTTP 4xx other than 429 for any method. Every retry SHALL stay within the policy's `max_retries`.

#### Scenario: Server returns 503 then succeeds
- **WHEN** the inner transport returns HTTP 503 on a `GET` then HTTP 200 on retry
- **THEN** the retrying transport SHALL transparently return the successful 200 response to the caller

#### Scenario: Client error other than 429 is not retried
- **WHEN** the inner transport returns HTTP 400
- **THEN** the retrying transport SHALL return that 400 response immediately without retrying

#### Scenario: Non-idempotent POST is not retried
- **WHEN** the inner transport returns HTTP 503 for a `POST` request, with or without an `idempotency_key`
- **THEN** the retrying transport SHALL make exactly one attempt and return the 503 response, so the SDK never re-issues an invoice the API may have created

#### Scenario: POST is not retried on a 429 response
- **WHEN** the inner transport returns HTTP 429 for a `POST` request, with or without an `idempotency_key`
- **THEN** the retrying transport SHALL make exactly one attempt and return the 429 response

#### Scenario: POST is not retried after it may have been sent
- **WHEN** the inner transport raises `Nfe::TimeoutError` with `phase: :maybe_sent` (for example a read timeout) for a `POST` request that carries an `idempotency_key`
- **THEN** the retrying transport SHALL make exactly one attempt and re-raise that error with its `phase` unchanged

#### Scenario: POST is retried when the connection never opened
- **WHEN** the inner transport raises `Nfe::ApiConnectionError` with `phase: :not_established` (for example a refused connection) for a `POST` request, and the next attempt succeeds
- **THEN** the retrying transport SHALL retry the `POST` and return the successful response

#### Scenario: A network error without an explicit phase is treated as maybe sent
- **WHEN** a custom inner transport raises `Nfe::ApiConnectionError` without a `phase` for a `POST` request
- **THEN** the retrying transport SHALL NOT retry it

#### Scenario: Retries exhausted
- **WHEN** the inner transport returns HTTP 503 on every attempt for an idempotent request up to the configured maximum
- **THEN** the retrying transport SHALL return the last 503 response (which the resource layer maps to `Nfe::ServerError`)

#### Scenario: Retry-After honored
- **WHEN** the inner transport returns HTTP 429 with `Retry-After: 5` for an idempotent request
- **THEN** the retrying transport SHALL wait at least 5 seconds (clamped to `max_delay`) before the next attempt

#### Scenario: Network error is retried then propagated
- **WHEN** the inner transport raises `Nfe::ApiConnectionError` on every attempt for an idempotent request
- **THEN** the retrying transport SHALL retry up to `max_retries` and then re-raise the last `Nfe::ApiConnectionError`

### Requirement: Error hierarchy
The SDK SHALL define an error hierarchy rooted at `Nfe::Error` (subclass of `StandardError`), with concrete subclasses: `AuthenticationError` (401), `AuthorizationError` (403), `InvalidRequestError` (400/422), `NotFoundError` (404), `ConflictError` (409), `RateLimitError` (429), `ServerError` (5xx), `ApiConnectionError` (network), `TimeoutError` (a subclass of `ApiConnectionError`), and `SignatureVerificationError` (webhook verification). `Nfe::Error` SHALL expose `status_code`, `request_id`, `error_code`, `response_body`, and `response_headers`, plus a `#to_h` for logging.

#### Scenario: Catching a specific error
- **WHEN** consumer code wraps a call with `rescue Nfe::NotFoundError`
- **THEN** the SDK SHALL raise that error specifically on HTTP 404 responses, not the base class

#### Scenario: Catching all SDK errors
- **WHEN** consumer code wraps a call with `rescue Nfe::Error`
- **THEN** every SDK-raised error SHALL be caught through this base class

#### Scenario: Timeout is a connection error
- **WHEN** consumer code wraps a call with `rescue Nfe::ApiConnectionError`
- **THEN** it SHALL also catch `Nfe::TimeoutError`, since `TimeoutError` is a subclass of `ApiConnectionError`

#### Scenario: Error carries response context
- **WHEN** any `Nfe::Error` derived from an HTTP response is raised
- **THEN** it SHALL expose `status_code`, `request_id`, `error_code`, `response_body`, and `response_headers`

### Requirement: ErrorFactory maps status and body to typed errors
The SDK SHALL provide `Nfe::ErrorFactory` with `from_response(response)` and `from_network_error(exception)`. `from_response` SHALL select the error class by status code (400/422 → `InvalidRequestError`, 401 → `AuthenticationError`, 403 → `AuthorizationError`, 404 → `NotFoundError`, 409 → `ConflictError`, 429 → `RateLimitError`, 500–599 → `ServerError`, other 4xx → `InvalidRequestError`, other ≥500 → `ServerError`). It SHALL extract `message` (from body keys `message`/`error`/`detail`/`details`/`errors`, or from the body itself when the body is a JSON string, as in `"pageCount must be between 1 and 50"`), `error_code` (from `code`/`errorCode`/`error_code`), and `request_id` (from header `x-request-id`, falling back to `x-correlation-id`). Because the extracted `message` echoes server input, the factory SHALL cap the message at a bounded length and scrub control characters before placing it on the error.

#### Scenario: Oversized server message is capped and scrubbed
- **WHEN** `from_response` receives a body whose `message` is very long or contains control characters
- **THEN** the resulting error message SHALL be truncated to a bounded length with control characters removed, so an attacker-controlled body cannot flood logs or inject terminal sequences

#### Scenario: 404 maps to NotFoundError
- **WHEN** `from_response` receives a `Response` with status 404
- **THEN** it SHALL return an `Nfe::NotFoundError` whose `status_code` is 404

#### Scenario: 422 maps to InvalidRequestError
- **WHEN** `from_response` receives a `Response` with status 422
- **THEN** it SHALL return an `Nfe::InvalidRequestError`

#### Scenario: Rate limit carries retry-after
- **WHEN** `from_response` receives status 429 with a `Retry-After: 30` header
- **THEN** it SHALL return an `Nfe::RateLimitError` whose `retry_after` is 30

#### Scenario: Message and request id extracted
- **WHEN** `from_response` receives a JSON body `{ "message": "CNPJ inválido", "code": "INVALID_CNPJ" }` with header `x-request-id: req_123`
- **THEN** the raised error SHALL have message `"CNPJ inválido"`, `error_code` `"INVALID_CNPJ"`, and `request_id` `"req_123"`

#### Scenario: JSON string body becomes the message
- **WHEN** `from_response` receives status 400 with the body `"pageCount must be between 1 and 50"` (a JSON string, not an object)
- **THEN** it SHALL return an `Nfe::InvalidRequestError` whose message is `pageCount must be between 1 and 50`
- **AND** the message SHALL pass through the same length cap and control-character scrubbing as a message read from an object
- **AND** a JSON string that is empty after scrubbing SHALL fall back to the default message

#### Scenario: Non-JSON body does not break the factory
- **WHEN** `from_response` receives a non-JSON body (e.g. HTML or plain text)
- **THEN** it SHALL still return the correct error class with a default message and SHALL NOT raise a parse error

#### Scenario: Network exception mapping
- **WHEN** `from_network_error` receives a `Net::ReadTimeout` or `Net::OpenTimeout`
- **THEN** it SHALL return an `Nfe::TimeoutError`; for `SocketError`, `Errno::ECONNREFUSED`, or `OpenSSL::SSL::SSLError` it SHALL return an `Nfe::ApiConnectionError`, preserving the original exception as cause

### Requirement: 202 responses are not auto-followed
The transport SHALL NOT follow HTTP 202 responses or any redirect automatically. The `Response` object SHALL expose the raw status code and headers (including `Location`) so the calling resource can implement the discriminated Pending/Issued contract (defined in `add-client-core`).

#### Scenario: API returns 202 with Location
- **WHEN** the transport receives HTTP 202 with `Location: /v1/companies/{id}/serviceinvoices/{invoiceId}`
- **THEN** it SHALL return a `Response` with `status == 202` and the `Location` header preserved, without fetching the resource at `Location`

### Requirement: User-Agent identification
Every outgoing request SHALL carry a `User-Agent` header in the format `NFE.io Ruby Client v<sdk-version> ruby/<ruby-version> (<platform>)`, built via `Nfe::Http::UserAgent.build`, unless the caller overrides it explicitly. The SDK version SHALL be read from `Nfe::VERSION`.

#### Scenario: Default User-Agent format
- **WHEN** `Nfe::Http::UserAgent.build` is called with `Nfe::VERSION == "1.0.0"` on Ruby 3.3
- **THEN** it SHALL return a string matching `NFE.io Ruby Client v1.0.0 ruby/3.3.0 (<platform>)`

### Requirement: API key authentication header
The SDK SHALL authenticate requests using the `Authorization` header carrying the API key verbatim, with no scheme prefix (no `Bearer`, no `Basic`), as the public NFE.io documentation shows (`Authorization: <key>`). The header value SHALL be the API key provided on the `Request` (resolved per host family by `Nfe::Configuration` in `add-client-core`). Every request issued through `Nfe::Client` SHALL carry at most one credential header, `Authorization`, and SHALL NOT carry an `X-NFE-APIKEY` header in any casing. It SHALL carry exactly one `Authorization` header unless the caller passes a credential entry whose value is nil (see the client-core requirement "Low-level request escape hatch"). The transport itself SHALL remain authentication-agnostic and send whatever auth header the `Request` carries.

#### Scenario: API key header sent
- **WHEN** a `Request` is built with header `Authorization` set to the configured key
- **THEN** the transport SHALL transmit that header verbatim to the wire

#### Scenario: Client requests use only the documented header
- **WHEN** an `Nfe::Client` configured with an `api_key` and a `data_api_key` issues one request to each of the six host families
- **THEN** each request SHALL carry `Authorization` with the key of that family, with no prefix
- **AND** no request SHALL carry an `X-NFE-APIKEY` header in any casing

#### Scenario: One credential line on the wire
- **WHEN** an `Nfe::Client` sends a request through the `Net::HTTP` transport with no credential entry in `headers:`, or with a lowercase `x-nfe-apikey` entry whose value is not nil
- **THEN** the request on the wire SHALL contain exactly one `Authorization` line
- **AND** it SHALL NOT contain an `X-NFE-APIKEY` line in any casing

### Requirement: Idempotency-Key slot
The `Nfe::Http::Request` SHALL carry an optional `idempotency_key`. The member is informational: transports SHALL send only `Request#headers`. When a request is issued through `Nfe::Client` (every resource method) with a non-empty `idempotency_key`, the client SHALL add the key to the request headers as `Idempotency-Key`, so every transport sends it on every attempt. An absent or empty key SHALL produce no `Idempotency-Key` header. Before any HTTP request, the client SHALL reject a key whose string form contains a control character (including CR, LF, and NUL) by raising `Nfe::InvalidRequestError`, and SHALL NOT send the request. The key SHALL NOT change whether a request is retried. The NFE.io API does not deduplicate on this header today, and the SDK documentation SHALL NOT claim that it does.

#### Scenario: Idempotency key sent when present
- **WHEN** a resource method is called through `Nfe::Client` with `idempotency_key: "9f1c..."`
- **THEN** the outgoing request SHALL carry the header `Idempotency-Key: 9f1c...`

#### Scenario: No idempotency key by default
- **WHEN** a resource method is called through `Nfe::Client` with `idempotency_key: nil` or `idempotency_key: ""`
- **THEN** the outgoing request SHALL NOT carry any `Idempotency-Key` header

#### Scenario: Key with a control character is rejected before the request
- **WHEN** a resource method is called with an `idempotency_key` that contains a CR, LF, or NUL character
- **THEN** the SDK SHALL raise `Nfe::InvalidRequestError` and SHALL NOT issue any HTTP request

#### Scenario: Transports send only the request headers
- **WHEN** a `Request` built with `idempotency_key: "k"` and no `Idempotency-Key` entry in `headers` is passed straight to a transport
- **THEN** the transport SHALL NOT add an `Idempotency-Key` header

#### Scenario: Key does not make a POST retry-eligible
- **WHEN** a `POST` request carries an `idempotency_key` and the API answers HTTP 503
- **THEN** the SDK SHALL NOT retry the request

### Requirement: Pluggable duck-typed logger with secret redaction
The SDK SHALL support an optional logger (a duck-typed object responding to `info`/`warn`/`error`, such as Ruby's stdlib `::Logger`), configured via `Nfe::Configuration` (in `add-client-core`). When provided, the transport layer SHALL log request start at `info`, retries at `warn`, and final failures at `error`. Before logging, it SHALL redact the values of sensitive headers — `X-NFE-APIKEY`, `Authorization`, `Idempotency-Key`, and any header whose name matches `/secret|apikey|token/i` — replacing them with `[REDACTED]`. The SDK SHALL NOT declare any logging gem as a runtime dependency.

#### Scenario: Logger provided and request fails
- **WHEN** a logger is configured and a request finally fails with HTTP 500
- **THEN** the logger SHALL receive at least one `error` entry including the method, URL, and status code, with the API key value redacted to `[REDACTED]`

#### Scenario: No logger provided
- **WHEN** no logger is configured
- **THEN** no logging SHALL occur and no logging gem SHALL be required at runtime

#### Scenario: Logging never breaks the request
- **WHEN** the configured logger itself raises while logging
- **THEN** the SDK SHALL rescue the logging error and complete the HTTP request normally

### Requirement: Request and response bodies are never logged by default
The SDK SHALL NOT log request or response BODIES by default. Default log entries SHALL be limited to the HTTP method, URL, status code, and `request_id`. Body logging SHALL be available only behind an explicit opt-in flag (`Nfe::Configuration#log_request_body`, defined in `add-client-core`); when enabled, any logged body SHALL be truncated to a bounded length and SHALL pass through redaction so that secrets and PII never appear verbatim. `Nfe::Error#response_body` SHALL remain available on raised errors for programmatic inspection, but SHALL NOT be auto-logged by the transport's default log entries.

#### Scenario: Bodies are omitted from default logs
- **WHEN** a logger is configured with no body-logging opt-in and a request carrying a CNPJ/CPF in its body fails with HTTP 422 whose response body echoes the CNPJ/CPF
- **THEN** no log line SHALL contain the request body, the response body, the CNPJ, the CPF, the API key, or the certificate password — only method, URL, status, and `request_id`

#### Scenario: Opt-in body logging is truncated and redacted
- **WHEN** `log_request_body` is explicitly enabled and a body is logged
- **THEN** the logged body SHALL be truncated to a bounded length and SHALL have sensitive values (API key, `Idempotency-Key`, secrets/tokens) redacted to `[REDACTED]`

### Requirement: Connection pool is thread-safe
The per-origin keep-alive connection pool inside `Nfe::Http::NetHttp` SHALL be guarded by a `Mutex`, so a single transport (and the `Client` that shares it) MAY be used concurrently from multiple threads without corrupting the pool or sharing a `Net::HTTP` socket across two in-flight requests. This makes a shared `Client` safe under Rails/Sidekiq/Puma multi-threaded execution.

#### Scenario: Concurrent requests share the transport safely
- **WHEN** multiple threads issue requests through the same `Nfe::Http::NetHttp` instance at the same time
- **THEN** access to the per-origin connection cache SHALL be serialized by a `Mutex` and no two threads SHALL use the same underlying socket simultaneously

### Requirement: Per-call request option overrides
The transport SHALL honor per-call overrides supplied by the resource layer via `Nfe::RequestOptions` (`Data.define` with `api_key`, `base_url`, `timeout`; defined in `add-client-core`). When a `Request` is built with such overrides, the transport SHALL use the overridden `base_url` and timeout for that single call and SHALL transmit the overridden API key in the `Authorization` header, without mutating any global configuration or affecting other concurrent calls. This enables multi-tenant per-call API keys without constructing a second `Client`.

#### Scenario: Per-call base URL and timeout override
- **WHEN** a single `Request` carries an overridden `base_url` and `read_timeout` derived from `Nfe::RequestOptions`
- **THEN** the transport SHALL route that one call to the overridden `base_url` with the overridden timeout, leaving the default configuration unchanged for subsequent calls

#### Scenario: Per-call API key override
- **WHEN** a single `Request` carries an API key derived from a per-call `Nfe::RequestOptions`
- **THEN** the transport SHALL send that key in `Authorization` for that call only, enabling multi-tenant usage from one shared `Client`

### Requirement: POST is retried only when the request never left the client
The transport SHALL NOT automatically re-send a `POST` request once it may have reached the server. The NFE.io API creates a new fiscal document on every emission `POST`, can create it and still answer 5xx, and does not deduplicate on `Idempotency-Key`. A `POST` SHALL be retried only after a network error whose `phase` is `:not_established`. The rule SHALL apply to every `POST` the SDK sends, not only to emissions. A caller-supplied `idempotency_key` SHALL NOT change this rule, and the transport SHALL NOT generate a key on its own. For `POST`, this rule matches the NFE.io Python SDK and diverges deliberately from SDKs that retry `POST` on 5xx or timeouts. The README, the MIGRATION guide, the YARD of every emission method, the `docs/` pages, and the AI skill SHALL document the rule and SHALL state that the API ignores `Idempotency-Key` today.

#### Scenario: POST without idempotency key is not retried on 5xx
- **WHEN** a `POST` request without an `idempotency_key` receives HTTP 503
- **THEN** the transport SHALL return the 503 response immediately without retrying, so an invoice is never re-issued automatically
- **AND** the request SHALL carry no `Idempotency-Key` header, because the SDK never generates a key

#### Scenario: POST with a caller-supplied idempotency key follows the same rule
- **WHEN** a `POST` request carries a caller-supplied `idempotency_key` and the read times out
- **THEN** the transport SHALL make exactly one attempt and SHALL raise `Nfe::TimeoutError` with `phase: :maybe_sent`

#### Scenario: POST whose connection never opened is retried
- **WHEN** a `POST` request fails because the connection was refused, and the next attempt succeeds
- **THEN** the transport SHALL retry it within `max_retries` and return the successful response

#### Scenario: Documentation does not promise deduplication
- **WHEN** an integrator reads the README, the MIGRATION guide, the emission YARD, the `docs/` pages, or the AI skill
- **THEN** none of them SHALL state that the server deduplicates an emission re-sent with the same `idempotency_key`
- **AND** none of them SHALL show an emission example that re-sends after `Nfe::RateLimitError`, `Nfe::ServerError`, or a `:maybe_sent` error without reconciling first

### Requirement: Network failures report whether the request may have been sent
`Nfe::ApiConnectionError`, and therefore `Nfe::TimeoutError`, SHALL expose `#phase`, whose value is `:not_established` or `:maybe_sent`.

- `:not_established` SHALL mean the request was provably never written to the network: name resolution failure, refused or unreachable connection, connect timeout, TLS handshake failure, or a proxy that refuses the `CONNECT` tunnel, while a new connection is being opened.
- `:maybe_sent` SHALL mean the request may have reached the server: write or read timeout, connection reset, unexpected EOF, malformed response, or any failure the transport cannot place.

When an error is built without an explicit phase, `#phase` SHALL be `:maybe_sent`. A phase outside these two values SHALL be rejected with `ArgumentError`. `#to_h` SHALL include the phase.

#### Scenario: Connection refused is not established
- **WHEN** the default transport sends a `POST` to a port where nothing listens
- **THEN** it SHALL raise `Nfe::ApiConnectionError` whose `phase` is `:not_established`

#### Scenario: Connect timeout is not established
- **WHEN** the default transport cannot open the new connection for a `POST` within `open_timeout`
- **THEN** it SHALL raise `Nfe::TimeoutError` whose `phase` is `:not_established`

#### Scenario: Proxy refuses the tunnel
- **WHEN** the HTTP proxy in use answers the `CONNECT` for a `POST` with a non-2xx status
- **THEN** the default transport SHALL raise `Nfe::ApiConnectionError` whose `phase` is `:not_established`

#### Scenario: Read timeout may have been sent
- **WHEN** the server accepts the connection and the `POST` but does not answer within `read_timeout`
- **THEN** the default transport SHALL raise `Nfe::TimeoutError` whose `phase` is `:maybe_sent`

#### Scenario: Default phase is the safe one
- **WHEN** code builds `Nfe::ApiConnectionError.new("boom")` without a phase
- **THEN** `#phase` SHALL return `:maybe_sent`

#### Scenario: Phase is part of the logging-safe hash
- **WHEN** `#to_h` is called on an `Nfe::ApiConnectionError`
- **THEN** the returned Hash SHALL include `phase:` with the error's phase

### Requirement: Polling and batch helpers are not part of v1.0
The HTTP transport SHALL deliver the raw 202 + `Location` contract but SHALL NOT implement polling (`pollUntilComplete` / `create_and_wait`) nor concurrent batch helpers (`create_batch`). These are explicitly deferred; the discriminated Pending/Issued contract (in `add-client-core`) plus `Nfe::FlowStatus` terminal-state checks are sufficient for manual polling loops.

#### Scenario: No automatic polling at the transport layer
- **WHEN** the transport returns a 202 with `Location`
- **THEN** it SHALL NOT issue any follow-up GET to that `Location`; resolving the async result is the caller's responsibility
