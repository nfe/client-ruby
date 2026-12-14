## MODIFIED Requirements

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
