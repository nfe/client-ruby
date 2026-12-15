## MODIFIED Requirements

### Requirement: Low-level request escape hatch
`Nfe::Client` SHALL expose an internal method to issue an arbitrary request against any family, allowing consumers and resources to call endpoints not yet wrapped by a resource. It SHALL resolve the family's host and key and apply the standard authorization and User-Agent headers. Caller-supplied `headers:` entries named `Authorization` or `X-NFE-APIKEY`, with the name compared case-insensitively and given as a String or a Symbol, are credential headers. The method SHALL collapse them into a single `Authorization` entry on the request it builds: the caller's `Authorization` value SHALL win over the caller's `X-NFE-APIKEY` value, which SHALL win over the resolved key (from `request_options` or from the family). A credential entry counts when present, even when its value is nil, and SHALL NOT fall back to the resolved key. The built request SHALL carry no `X-NFE-APIKEY` entry, so the credential it exposes matches the credential sent on the wire.

#### Scenario: Calling an unwrapped endpoint
- **WHEN** a consumer calls `client.request(:get, family: :main, path: "/v1/some/new/endpoint")`
- **THEN** the SDK SHALL issue the request to `https://api.nfe.io/v1/some/new/endpoint` with the main key in `Authorization` and the standard headers, returning the raw response

#### Scenario: X-NFE-APIKEY in headers swaps the key
- **WHEN** a consumer calls `client.request` with an `X-NFE-APIKEY` entry in `headers:`, in any casing and as a String or a Symbol, and with no `Authorization` entry
- **THEN** the request SHALL carry `Authorization` with the value of that entry
- **AND** the request SHALL NOT carry `X-NFE-APIKEY`
- **AND** the request headers SHALL hold exactly one credential entry, `Authorization`, with that value

#### Scenario: Authorization in headers wins
- **WHEN** a consumer calls `client.request` with both an `Authorization` entry and an `X-NFE-APIKEY` entry in `headers:`
- **THEN** the request SHALL carry only the `Authorization` value from `headers:`
- **AND** the request SHALL NOT carry `X-NFE-APIKEY`

#### Scenario: Credential header wins over a per-call key
- **WHEN** a consumer calls `client.request` with `request_options: Nfe::RequestOptions.new(api_key: "tenant")` and an `X-NFE-APIKEY` entry in `headers:`
- **THEN** the request SHALL carry `Authorization` with the value of the `X-NFE-APIKEY` entry, not `"tenant"`

#### Scenario: A nil credential header does not fall back to the resolved key
- **WHEN** a consumer calls `client.request` with an `X-NFE-APIKEY` or `Authorization` entry whose value is nil in `headers:`
- **THEN** the request SHALL NOT carry the configured key or the per-call key
- **AND** the request on the wire SHALL carry no credential header

#### Scenario: A nil Authorization wins over a non-nil X-NFE-APIKEY
- **WHEN** a consumer calls `client.request` with an `Authorization` entry whose value is nil and an `X-NFE-APIKEY` entry with a key in `headers:`
- **THEN** the request on the wire SHALL carry no credential header
