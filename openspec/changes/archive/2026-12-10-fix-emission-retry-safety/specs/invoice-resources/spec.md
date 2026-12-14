## MODIFIED Requirements

### Requirement: Emission methods accept an idempotency key and per-call request options
The emission methods — `create` on `ServiceInvoices`, and `create` and `create_with_state_tax` on `ProductInvoices` and `ConsumerInvoices` — SHALL accept two optional keyword arguments: `idempotency_key:` (default `nil`) and `request_options:` (default `nil`).

When `idempotency_key:` is supplied, the SDK SHALL validate it and send it as the HTTP `Idempotency-Key` request header, as defined in `http-transport`. The NFE.io API does not deduplicate emissions on this header today: an emission re-sent with the same key can issue a second fiscal document. The SDK SHALL NOT re-send an emission `POST` that may have reached the server, with or without a key (see `http-transport`). When the transport does not retry a failure, or its retries are exhausted, the SDK SHALL raise the error to the caller. A network error SHALL carry its `phase`, so the caller can tell a request that never left the client (`:not_established`, safe to re-send) from one the API may have processed (`:maybe_sent`, to reconcile before any re-send).

When `request_options:` is supplied, it SHALL be a `Nfe::RequestOptions` value object (provided by `add-client-core`) and `Nfe::Resources::AbstractResource` SHALL thread its `api_key`/`base_url`/`timeout` overrides into the request for that single call, without requiring a second `Client`. This capability SHALL NOT redefine `Nfe::RequestOptions`; it consumes it.

#### Scenario: Idempotency key sent as a header
- **WHEN** `create(company_id:, data:, idempotency_key: 'order-42')` is called
- **THEN** the issued HTTP POST SHALL carry the header `Idempotency-Key: order-42`

#### Scenario: Safe retry reuses the same key
- **WHEN** an emission call raises `Nfe::ApiConnectionError` whose `phase` is `:not_established`, and the caller re-invokes the same method with the SAME `idempotency_key:`
- **THEN** the SDK SHALL send the identical `Idempotency-Key` header on the new request
- **AND** the SDK documentation SHALL attribute the safety of this re-send to the `:not_established` phase, not to the key

#### Scenario: Emission timeout is raised, not retried
- **WHEN** an emission call that carries an `idempotency_key:` times out while it waits for the response
- **THEN** the SDK SHALL send the POST exactly once
- **AND** it SHALL raise `Nfe::TimeoutError` whose `phase` is `:maybe_sent`

#### Scenario: Emission 5xx is raised, not retried
- **WHEN** an emission call receives HTTP 503
- **THEN** the SDK SHALL send the POST exactly once and SHALL raise `Nfe::ServerError`

#### Scenario: Per-call request options override the client defaults
- **WHEN** `create(company_id:, data:, request_options: Nfe::RequestOptions.new(api_key: 'tenant-key', base_url: nil, timeout: nil))` is called
- **THEN** that single request SHALL authenticate with `tenant-key` instead of the `Client`'s default api_key, leaving the shared `Client` unchanged

#### Scenario: Emission without the optional kwargs is unchanged
- **WHEN** `create(company_id:, data:)` is called without `idempotency_key:` or `request_options:`
- **THEN** the SDK SHALL issue the request with no `Idempotency-Key` header and using the `Client`'s default configuration
