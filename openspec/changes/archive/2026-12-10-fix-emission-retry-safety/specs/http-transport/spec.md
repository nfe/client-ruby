## RENAMED Requirements

- FROM: `### Requirement: Retrying transport for transient failures on idempotent requests`
- TO: `### Requirement: Retrying transport for transient failures, by method and failure phase`

## MODIFIED Requirements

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

## REMOVED Requirements

### Requirement: POST is not auto-retried even with an idempotency key available
**Reason**: The requirement made a `POST` that carries an `idempotency_key` retry-eligible on 429, 5xx, and every network error. The NFE.io API ignores `Idempotency-Key`, so each retry could issue a duplicate fiscal document (nfe/client-ruby#20). The name also no longer fits: a `POST` is now retried, but only when its connection never opened.
**Migration**: Replaced by "POST is retried only when the request never left the client" (ADDED below). Callers that passed `idempotency_key:` to get automatic retries must reconcile after an error instead. `Nfe::ApiConnectionError#phase` tells them whether a re-send is safe (`:not_established`) or needs reconciliation first (`:maybe_sent`).

## ADDED Requirements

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
