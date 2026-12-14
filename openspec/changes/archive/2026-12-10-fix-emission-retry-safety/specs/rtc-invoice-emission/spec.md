## MODIFIED Requirements

### Requirement: RTC service-invoice emission supports the discriminated 202 contract

`Nfe::Resources::ServiceInvoicesRtc#create` SHALL accept keyword arguments `company_id:` and `data:`, where `data` is an `Nfe::Generated::ServiceInvoiceRtcV1::NFSeRequest` value object or a `Hash`. It SHALL issue `POST /companies/{company_id}/serviceinvoices` and SHALL return either a `Nfe::Resources::ServiceInvoiceRtcPending` (when the API responds HTTP 202 with a `Location` header) or a `Nfe::Resources::ServiceInvoiceRtcIssued` (when the API responds HTTP 201 with the materialized invoice body).

The RTC layout SHALL be selected by the presence of the `ibsCbs` group in the payload — there is no header or query parameter. This is the same endpoint the classic `service_invoices` resource uses.

`#create` SHALL additionally accept an optional `idempotency_key:` keyword and an optional `request_options:` keyword (an `Nfe::RequestOptions` from `add-client-core`, threaded into the request to override `api_key`/`base_url`/`timeout` per call). The key SHALL be validated and sent as the `Idempotency-Key` HTTP header, as defined in `http-transport`; the API does not deduplicate on it today. The transport SHALL NOT re-send the `POST` once it may have reached the server, with or without a key.

#### Scenario: Idempotency key forwarded as a header

- **WHEN** `create(company_id:, data:, idempotency_key: "service-rtc-42")` is called
- **THEN** the outgoing request SHALL carry the `Idempotency-Key: service-rtc-42` header
- **AND** when `idempotency_key:` is omitted, no `Idempotency-Key` header SHALL be sent

#### Scenario: Emission timeout is raised, not retried

- **WHEN** `create(company_id:, data:, idempotency_key: "service-rtc-42")` times out while it waits for the response
- **THEN** the SDK SHALL send the POST exactly once
- **AND** it SHALL raise `Nfe::TimeoutError` whose `phase` is `:maybe_sent`

#### Scenario: Per-call request options override the Client defaults

- **WHEN** `create(company_id:, data:, request_options: Nfe::RequestOptions.new(api_key: "tenant-key", base_url: nil, timeout: nil))` is called
- **THEN** the request SHALL authenticate with `tenant-key` for that call only, without mutating the shared Client

#### Scenario: Async emission returns a Pending result

- **WHEN** `client.service_invoices_rtc.create(company_id:, data:)` is called and the API responds HTTP 202 with `Location: /v1/companies/{company_id}/serviceinvoices/{invoice_id}`
- **THEN** the method SHALL return a `Nfe::Resources::ServiceInvoiceRtcPending` whose `invoice_id` matches the final path segment of the `Location` header (extracted via `%r{serviceinvoices/([a-z0-9-]+)}i`)
- **AND** whose `location` matches the header value

#### Scenario: Immediate emission returns an Issued result

- **WHEN** the API responds HTTP 201 with the invoice body
- **THEN** the method SHALL return a `Nfe::Resources::ServiceInvoiceRtcIssued` whose `resource` returns a service-invoice RTC DTO hydrated from the response body

#### Scenario: 202 without a Location header raises a processing error

- **WHEN** the API responds HTTP 202 but omits the `Location` header
- **THEN** the SDK SHALL raise `Nfe::InvoiceProcessingError`

#### Scenario: Payload carries the ibsCbs group

- **WHEN** `create` is called with the spec's minimum payload (`borrower`, `cityServiceCode`, `federalServiceCode`, `description`, `servicesAmount`, `nbsCode`, and an `ibsCbs` group)
- **THEN** the serialized request body SHALL contain the `ibsCbs` group with `operationIndicator` matching `^[0-9]{6}$` and a `classCode` of at most 6 characters
- **AND** both `operationIndicator` and `classCode` SHALL be required within the `ibsCbs` group

### Requirement: RTC product-invoice emission supports the discriminated 202 contract

`Nfe::Resources::ProductInvoicesRtc#create` SHALL accept keyword arguments `company_id:` and `data:`, where `data` is an `Nfe::Generated::ProductInvoiceRtcV1::ProductInvoiceRequest` value object or a `Hash`. It SHALL issue `POST /companies/{company_id}/productinvoices` and SHALL return either a `Nfe::Resources::ProductInvoiceRtcPending` (when the API responds HTTP 202 with a `Location` header) or a `Nfe::Resources::ProductInvoiceRtcIssued` (when the API responds HTTP 201 with the materialized invoice body).

The RTC layout SHALL be selected by the presence of the item-level `IBSCBS` group in the payload — there SHALL be no header or query parameter. This is the same endpoint the classic `product_invoices` resource uses. Emission SHALL be treated as asynchronous regardless of whether the API returns HTTP 201 or 202.

Both `#create` and `#create_with_state_tax` SHALL additionally accept an optional `idempotency_key:` keyword and an optional `request_options:` keyword (an `Nfe::RequestOptions` from `add-client-core`, threaded into the request to override `api_key`/`base_url`/`timeout` per call). The key SHALL be validated and sent as the `Idempotency-Key` HTTP header, as defined in `http-transport`; the API does not deduplicate on it today. The transport SHALL NOT re-send the `POST` once it may have reached the server, with or without a key.

#### Scenario: Idempotency key forwarded as a header

- **WHEN** `create(company_id:, data:, idempotency_key: "product-rtc-42")` is called
- **THEN** the outgoing request SHALL carry the `Idempotency-Key: product-rtc-42` header
- **AND** when `idempotency_key:` is omitted, no `Idempotency-Key` header SHALL be sent

#### Scenario: Emission timeout is raised, not retried

- **WHEN** `create(company_id:, data:, idempotency_key: "product-rtc-42")` times out while it waits for the response
- **THEN** the SDK SHALL send the POST exactly once
- **AND** it SHALL raise `Nfe::TimeoutError` whose `phase` is `:maybe_sent`

#### Scenario: Per-call request options override the Client defaults

- **WHEN** `create(company_id:, data:, request_options: Nfe::RequestOptions.new(api_key: "tenant-key", base_url: nil, timeout: nil))` is called
- **THEN** the request SHALL authenticate with `tenant-key` for that call only, without mutating the shared Client

#### Scenario: Async product emission returns a Pending result

- **WHEN** `client.product_invoices_rtc.create(company_id:, data:)` is called and the API responds HTTP 202 with `Location: /v2/companies/{company_id}/productinvoices/{invoice_id}`
- **THEN** the method SHALL return a `Nfe::Resources::ProductInvoiceRtcPending` whose `invoice_id` matches the final path segment of the `Location` header (extracted via `%r{productinvoices/([a-z0-9-]+)}i`)
- **AND** whose `location` matches the header value

#### Scenario: Immediate product emission returns an Issued result

- **WHEN** the API responds HTTP 201 with the invoice body
- **THEN** the method SHALL return a `Nfe::Resources::ProductInvoiceRtcIssued` whose `resource` returns a `Nfe::Generated::ProductInvoiceRtcV1::InvoiceResource` hydrated from the response body

#### Scenario: 202 without a Location header raises a processing error

- **WHEN** the API responds HTTP 202 but omits the `Location` header
- **THEN** the SDK SHALL raise `Nfe::InvoiceProcessingError`

#### Scenario: No discriminator header or parameter is sent

- **WHEN** `create` is called with a payload carrying the item-level `IBSCBS` group
- **THEN** the serialized request SHALL select the RTC layout solely by payload shape
- **AND** no header or query parameter naming a `model`/`mod` or RTC flag SHALL be added to the request
