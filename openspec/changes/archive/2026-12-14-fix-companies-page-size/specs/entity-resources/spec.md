## MODIFIED Requirements

### Requirement: Companies CRUD with response unwrapping
`Nfe::Resources::Companies` SHALL expose `create`, `list`, `list_all`, `list_each`, `retrieve`, `update`, and `remove` against `/companies`. The NFE.io API wraps responses in `{"companies" => <object|array>}`; the resource SHALL transparently unwrap that envelope before hydrating a `Nfe::Company` value object.

`GET /v1/companies` accepts `pageCount` from 2 to 50 and answers HTTP 400 outside that range (live probe, 2026-12-10). `list` SHALL default `page_count` to 50, and `list_each` SHALL request pages of 50 and stop at the first page with fewer than 50 items, so that `list_all` and every helper built on `list_each` work against the real API with their defaults. The SDK SHALL send an explicit `page_count` as given, without client-side range validation, because the OpenAPI document does not declare the range and the API may change it.

#### Scenario: Create returns hydrated value object
- **WHEN** `create(data)` succeeds with the API responding `{"companies" => {"id" => "abc", "name" => "Acme"}}`
- **THEN** the method SHALL return a `Nfe::Company` whose `id` and other fields are populated

#### Scenario: List pagination converts 1-based to 0-based
- **WHEN** `list(page_count: 20, page_index: 0)` is called and the API responds `{"companies" => [...], "page" => 1}`
- **THEN** the method SHALL return a `Nfe::ListResponse` whose `page.page_index` is `0` (the API uses 1-based indexing and the resource converts to 0-based)

#### Scenario: list defaults to the API page-size limit
- **WHEN** `list` is called without arguments
- **THEN** the request SHALL carry `pageIndex=1` and `pageCount=50`
- **AND** the returned `Nfe::ListResponse` SHALL have `page.page_count` equal to 50

#### Scenario: list_all auto-paginates
- **WHEN** `list_all` is called against an account with 120 companies
- **THEN** the method SHALL issue 3 GET requests, each with `pageCount=50`, stop after the page that returns 20 items, and return a single `Array` with the 120 companies

#### Scenario: list_each streams via an Enumerator
- **WHEN** `list_each` is called without a block
- **THEN** the method SHALL return an `Enumerator` that fetches pages on demand and yields one `Nfe::Company` at a time

#### Scenario: Helpers built on list_each stay within the limit
- **WHEN** `find_by_tax_number`, `find_by_name`, `get_companies_with_certificates`, or `get_companies_with_expiring_certificates` lists companies
- **THEN** no request they send SHALL carry `pageCount` above 50

#### Scenario: Explicit page_count is sent as given
- **WHEN** `list(page_count: 51)` is called
- **THEN** the SDK SHALL send `pageCount=51` without validating it
- **AND** when the API answers HTTP 400 with a reason, the SDK SHALL raise `Nfe::InvalidRequestError` whose message is that reason

#### Scenario: Remove returns deletion confirmation
- **WHEN** `remove(company_id)` succeeds
- **THEN** the method SHALL return `{ deleted: true, id: company_id }`

#### Scenario: Not found surfaces typed error
- **WHEN** `retrieve(company_id)` receives HTTP 404 from the API
- **THEN** the SDK SHALL raise `Nfe::NotFoundError`
