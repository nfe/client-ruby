## MODIFIED Requirements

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

### Requirement: Per-call request option overrides
The transport SHALL honor per-call overrides supplied by the resource layer via `Nfe::RequestOptions` (`Data.define` with `api_key`, `base_url`, `timeout`; defined in `add-client-core`). When a `Request` is built with such overrides, the transport SHALL use the overridden `base_url` and timeout for that single call and SHALL transmit the overridden API key in the `Authorization` header, without mutating any global configuration or affecting other concurrent calls. This enables multi-tenant per-call API keys without constructing a second `Client`.

#### Scenario: Per-call base URL and timeout override
- **WHEN** a single `Request` carries an overridden `base_url` and `read_timeout` derived from `Nfe::RequestOptions`
- **THEN** the transport SHALL route that one call to the overridden `base_url` with the overridden timeout, leaving the default configuration unchanged for subsequent calls

#### Scenario: Per-call API key override
- **WHEN** a single `Request` carries an API key derived from a per-call `Nfe::RequestOptions`
- **THEN** the transport SHALL send that key in `Authorization` for that call only, enabling multi-tenant usage from one shared `Client`
