# Changelog

Todas as mudanças relevantes deste projeto são documentadas aqui.

O formato segue o [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/),
e o projeto adere ao [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [Não lançado]

### Documentação

- **Chave de API v2 (`brs_` e `brg_`)**: o `docs/configuration.md` explica como criar a chave
  para uma assinatura só, a permissão "Consultar emitente" e o que a chave v2 não lê.

## [1.2.2] - 2026-12-15

> Troca o cabeçalho da chave de API, como pede a issue
> [nfe/client-ruby#24](https://github.com/nfe/client-ruby/issues/24): o SDK
> enviava a chave no `X-NFE-APIKEY`, que a documentação não cita, e passa a
> enviar `Authorization: <chave>`, a forma documentada.

### Alterado

- **Cabeçalho da chave de API**: o SDK passa a enviar a chave no cabeçalho
  `Authorization`, sem prefixo (`Authorization: <chave>`), como mostra a
  documentação da API. Da 1.0.0 à 1.2.1, ele enviava a chave no `X-NFE-APIKEY`,
  que a documentação não cita. Agora nenhum pedido leva esse cabeçalho. A troca
  vale para os 6 hosts, para as duas chaves (`api_key` e `data_api_key`) e para
  a chave de `Nfe::RequestOptions#api_key`. A API pública do SDK não muda.
  - Quem pode notar: testes com stub que conferem o nome do cabeçalho (WebMock,
    VCR); filtros de log, de proxy ou de cassete que escondem a chave pelo nome
    `X-NFE-APIKEY`; e gateways próprios, configurados em `base_url_overrides` ou
    em `RequestOptions#base_url`, que usam ou reescrevem o `Authorization`.
  - O que fazer: conferir e filtrar o `Authorization`. O logger do SDK já troca
    o valor dos dois cabeçalhos por `[REDACTED]`.
- **Cabeçalhos de credencial em `Client#request(headers:)`**: as entradas
  `Authorization` e `X-NFE-APIKEY`, com o nome em qualquer grafia, como String
  ou Symbol, viram uma entrada só, `Authorization`. Vale o `Authorization` de
  `headers:`; sem ele, o `X-NFE-APIKEY` de `headers:`; sem os dois, a chave
  resolvida. Quem passa `X-NFE-APIKEY` em `headers:` continua trocando a chave,
  e o pedido leva uma credencial só. Para trocar a chave numa chamada, prefira
  `request_options:`.
- **Credencial nil em `Client#request(headers:)`**: uma entrada de credencial
  com valor nil conta e não cai para a chave resolvida, então o pedido sai sem
  credencial. Com o `X-NFE-APIKEY`, já era assim. Com o `Authorization`, é
  novo: até a 1.2.1, um `Authorization` nil não tirava a chave, que saía no
  `X-NFE-APIKEY`.

## [1.2.1] - 2026-12-14

> Corrige a paginação de empresas da issue
> [nfe/client-ruby#21](https://github.com/nfe/client-ruby/issues/21): o SDK
> pedia 100 empresas por página, mas a API só aceita `pageCount` de 2 a 50.

### Corrigido

- **Paginação de `companies`**: `list` usava `page_count: 100` como padrão, e
  `list_each` pedia páginas de 100. Acima de 50, a API responde HTTP 400. Por
  isso, estes métodos falhavam no primeiro pedido: `list` sem `page_count`,
  `list_each`, `list_all`, `find_by_tax_number`, `find_by_name`,
  `get_companies_with_certificates` e `get_companies_with_expiring_certificates`.
  Agora o padrão e o tamanho de página são 50
  (`Nfe::Resources::Companies::PAGE_SIZE`). Um `page_count` explícito continua
  indo como o chamador passou, sem validação no cliente.
- **Motivo do erro**: quando o corpo do erro é uma string JSON, como
  `"pageCount must be between 1 and 50"`, essa string vira a mensagem do erro.
  Antes, o chamador via só "API request failed with HTTP 400". A string passa
  pela mesma limpeza da mensagem lida de um objeto: limite de tamanho e remoção
  de caracteres de controle. Isso também mostra o motivo de outros erros, como
  o HTTP 400 de um `externalId` repetido na NFS-e.

### Alterado

- O guia de empresas, o `MIGRATION.md` e a skill usam `page_count: 50` nos
  exemplos, e o guia explica a faixa aceita.
- O smoke de leitura passa a chamar `companies.list` sem argumentos e
  `companies.list_each`. O smoke de escrita volta a usar `companies.list_each`.

## [1.2.0] - 2026-12-14

> Corrige o risco de nota em duplicidade da issue
> [nfe/client-ruby#20](https://github.com/nfe/client-ruby/issues/20): o SDK
> repetia o `POST` de emissão quando recebia `idempotency_key:`, mas a API não
> deduplica por esse header. Para `POST`, a regra de retentativa passa a ser a
> do SDK Python.

### Corrigido

- **Retentativa de `POST`**: com `idempotency_key:`, um `POST` de emissão era
  repetido até 3 vezes em 429, 5xx, timeout de leitura e reset de conexão. A API
  ignora o header `Idempotency-Key` e pode criar a nota mesmo quando responde
  5xx, então cada repetição podia emitir outra nota. Agora um `POST` só é
  repetido quando a conexão nem abriu (`:not_established`), com ou sem chave.
  `GET`, `HEAD`, `PUT` e `DELETE` seguem como antes.
- **Header `Idempotency-Key`**: a chave passada em `idempotency_key:` não saía
  no pedido. Agora o `Client` envia o header, e todo transporte o recebe em
  `Request#headers`. A doc diz que a API ignora o header hoje.
- **Log de falha final**: a linha `error` do logger deixa de gravar os primeiros
  256 bytes do corpo da resposta, que podiam trazer CNPJ ou CPF. A linha traz o
  método, a URL, o status e o `request_id`.
- A doc, o YARD e a skill deixam de ensinar o reenvio de uma emissão "com a
  mesma chave" e o `retry` de `create` depois de `Nfe::RateLimitError`.

### Adicionado

- `Nfe::ApiConnectionError#phase` (herdado por `Nfe::TimeoutError`):
  `:not_established` quando o pedido não saiu do cliente (DNS, conexão recusada,
  timeout de conexão, TLS, proxy que recusa o túnel) e `:maybe_sent` quando ele
  pode ter chegado à API (timeout de leitura, reset, resposta malformada). Um
  erro criado sem fase vale `:maybe_sent`. `#to_h` inclui a fase.
- `Nfe::ErrorFactory.from_network_error` aceita `phase:` (padrão `:maybe_sent`).
  Um transporte próprio que use esse helper pode marcar `:not_established`.
- Seção "Retentativas e emissão segura" no `README.md`.

### Alterado

- Todo `POST` usa uma conexão própria, fora do pool, com `Connection: close`, e
  é repetido só quando essa conexão não abriu. Isso vale também para
  inutilização, cadastros, upload de certificado, cálculo de tributos e
  manifestação: antes, um `POST` sem chave nunca era repetido. A conexão própria
  soma a cada `POST` a latência de um handshake TCP e TLS.
- Um proxy que recusa o túnel `CONNECT` passa a levantar
  `Nfe::ApiConnectionError` com `:not_established`, em qualquer método. Antes, a
  exceção do `net/http` (`Net::HTTPClientException` e afins) escapava sem
  tradução e sem retentativa. Agora esse erro segue a regra de retentativa de
  `:not_established`.
- `Request#idempotent?` depende só do método HTTP; a chave não muda o resultado.
- Uma `idempotency_key` vazia não gera header.
- Uma `idempotency_key` com caractere de controle (CR, LF, NUL, TAB e outros)
  levanta `Nfe::InvalidRequestError` antes do envio.
- As linhas de log de retentativa e de falha final trazem `phase=` nos erros de
  rede.

## [1.1.0] - 2026-07-09

> Duas correções de contrato contra a API real: o CRUD de webhooks (provado por
> sonda ao vivo, 2026-07-02/03, três contas) e a cobertura do retrieve de NFS-e
> (o DTO descartava mais da metade dos campos). Em ambas, o contrato correto
> sempre esteve nos specs oficiais (`openapi/nf-servico-v1.yaml` e equivalentes) —
> o código manuscrito havia divergido deles.

### Corrigido

- **O CRUD de webhooks funcionava 0% das vezes**: a rota company-scoped
  `/v1/companies/{id}/webhooks` retorna 404 na API atual. O contrato real é
  account-scoped (`/v2/webhooks`) e exige o request envelopado em
  `{ "webHook": {...} }` (sem ele responde
  `400 "missing required properties: 'webHook'"`), devolvendo a resposta também
  envelopada. Os novos métodos account-scoped envelopam o request
  (create/update) e desembrulham as respostas (create/retrieve/update/list),
  com fallback defensivo para corpo cru.
- **`Nfe::ServiceInvoice` descartava ~25 dos 44 campos do retrieve de NFS-e**
  (toda a árvore de retenções, `provider`, `taxationType`, `location`,
  `approximateTax`, ...): o `from_api` agora preserva o payload completo em
  `invoice.raw` (padrão do `ConsumerInvoice`), em todas as leituras
  (list/retrieve/cancel/201-issued).

### Adicionado

- Métodos account-scoped em `client.webhooks`: `list_account_webhooks`,
  `create_account_webhook`, `retrieve_account_webhook`,
  `update_account_webhook`, `delete_account_webhook`,
  `delete_all_account_webhooks` (destrutivo, nome propositalmente distinto),
  `ping_account_webhook` e `fetch_event_types`.
- Value object **`Nfe::AccountWebhook`** (`Data.define`, com RBS) com o shape
  real da API: `uri`, `content_type`, `secret` (32–64 caracteres, ecoado no
  create e omitido nas leituras), `filters`, `insecure_ssl`, `headers`,
  `properties`, `status`, `created_on`, `modified_on`. Nota: o spec declara
  `contentType`/`status` como enums inteiros, mas a API serializa strings
  (`"json"`, `"Active"`) — o DTO segue o fio real.
- `fetch_event_types` retorna os event types reais de
  `GET /v2/webhooks/eventTypes` (46 ids ao vivo, padrão
  `service_invoice.*`/`product_invoice.*`/`consumer_invoice.*`).
- Teste de alinhamento (RSpec + Psych) amarrando o `Nfe::AccountWebhook` ao
  schema de `/v2/webhooks` em `openapi/nf-servico-v1.yaml` — um sync de spec
  que mude o contrato de webhooks quebra a suíte em vez de driftar.
- YARD do `create_account_webhook` documenta a verificação de URI na criação
  (a NFE.io faz um ping e exige resposta 2xx) e o `secret` de 32–64 caracteres.
- YARD do `update_account_webhook` documenta que o `PUT` é substituição
  integral (confirmado ao vivo em 2026-07-03): campos omitidos voltam ao
  padrão — update sem `status` **desativa o webhook**. Envie o objeto completo
  (parta do retrieve).
- Campos de ISS tipados em `Nfe::ServiceInvoice`: `base_tax_amount`,
  `iss_rate`, `iss_tax_amount`.
- Value object **`Nfe::ServiceInvoiceBorrower`** (tomador, com RBS):
  `federal_tax_number` sempre `String` (tolerante ao CNPJ alfanumérico da
  IN RFB 2.229/2024, fio Integer ou String) e **ponte Hash** — leituras
  `borrower["..."]`/`borrower.dig(...)` continuam funcionando (delegam ao
  payload cru), agora ao lado dos leitores tipados.
- Teste de alinhamento (RSpec + Psych) amarrando `Nfe::ServiceInvoice` ao
  schema inline do retrieve em `openapi/nf-servico-v1.yaml`, **ancorado por
  path** (há colisão de `operationId` no spec) — também serve de gatilho de
  migração: quando a resposta for componentizada upstream, o teste falha e
  sinaliza migrar para o modelo gerado.
- Spec `nf-servico-v1.yaml` atualizado (respostas de erro tipadas com
  `ErrorsResource` em `components.schemas`) + namespace gerado
  `Nfe::Generated::NfServicoV1` (somente o modelo de erros; a resposta de
  sucesso segue inline e o DTO manuscrito).

### Deprecado

- Métodos company-scoped de webhooks (`list`, `create`, `retrieve`, `update`,
  `delete`, `test` sobre `/v1/companies/{id}/webhooks`): a rota retorna **404**
  na API atual (confirmado em três contas, 2026-07-02/03). Use os equivalentes
  account-scoped. O comportamento não mudou; remoção fica para a próxima major.
- `Nfe::WebhookSubscription` (`url`/`events`/`active`) e
  `get_available_events`/`AVAILABLE_EVENTS` (literais `invoice.*`): shapes e
  eventos que a API real rejeita ou desconhece. Use `Nfe::AccountWebhook` e
  `fetch_event_types`.
- `Nfe::ServiceInvoice#pdf` e `#xml`: campos-fantasma — a resposta do retrieve
  não os traz (sempre `nil`). Use `download_pdf`/`download_xml`. Remoção na
  próxima major.

## [1.0.0] - 2026-07-02

### Adicionado

- `Nfe::Client.new(api_key:)` — entrypoint por instância (estilo Stripe), com fallback de
  credencial via `ENV["NFE_API_KEY"]` / `ENV["NFE_DATA_API_KEY"]` (o argumento explícito vence).
- 19 acessores de recurso `snake_case` e lazy — 17 canônicos (`service_invoices`,
  `product_invoices`, `consumer_invoices`, `transportation_invoices`,
  `inbound_product_invoices`, `product_invoice_query`, `consumer_invoice_query`, `companies`,
  `legal_people`, `natural_people`, `webhooks`, `addresses`, `legal_entity_lookup`,
  `natural_person_lookup`, `tax_calculation`, `tax_codes`, `state_taxes`) mais 2 RTC
  (`service_invoices_rtc`, `product_invoices_rtc`).
- Modelos imutáveis `Data.define` gerados a partir das specs OpenAPI, com assinaturas RBS
  (`sig/**/*.rbs`) verificáveis pelo Steep e empacotadas na gem para type-check no consumidor.
- Contrato assíncrono 202 discriminado: `create` retorna um `*Pending`
  (`pending? -> true`/`issued? -> false`) ou um `*Issued` (`issued? -> true`); polling via
  `retrieve` até `Nfe::FlowStatus.terminal?(flow_status)`.
- Emissão RTC com tributos IBS/CBS/IS (`service_invoices_rtc`, `product_invoices_rtc`).
- Verificação de webhook HMAC-SHA1 sobre os bytes crus da requisição
  (`Nfe::Webhook.verify_signature`, comparação timing-safe, nunca levanta exceção) e
  `Nfe::Webhook.construct_event`.
- Roteamento multi-host automático por recurso (`api.nfe.io`, `api.nfse.io`,
  `address.api.nfe.io`, `legalentity.api.nfe.io`, `naturalperson.api.nfe.io`, `nfe.api.nfe.io`).
- Retry com backoff configurável (`max_retries`) para falhas transitórias.
- Downloads binários (String `ASCII-8BIT`) para a maioria dos recursos; exceção:
  `product_invoices` e `product_invoices_rtc` retornam `Nfe::NfeFileResource` (value object `{uri}`).
- `Nfe::DateNormalizer` para normalização consistente de datas.
- Modelo de duas chaves (`api_key` + `data_api_key`) com seleção automática por família de recurso.

### Alterado

- Namespace unificado em `Nfe`.
- Piso de Ruby elevado para **3.2+**.
- Paginação suporta os dois estilos da API: por página (`service_invoices`) e por cursor
  (`product`/`consumer`/`state_taxes`), via `Nfe::ListResponse`/`Nfe::ListPage`.
- Configuração migrada da API global para `Nfe::Client` por instância — ver `MIGRATION.md`.

### Removido

- Dependência de runtime `rest-client`.
- Configuração global `Nfe.api_key`.
- Classes achatadas da série `0.3.x` (ex.: `Nfe::ServiceInvoice.company_id(...).create`),
  preservadas no branch `0.x-legacy`.

## [0.3.2]

- Última versão da série `0.x` (legada, baseada em `rest-client`). Congelada, sem manutenção.

[Não lançado]: https://github.com/nfe/client-ruby/compare/v1.2.2...HEAD
[1.2.2]: https://github.com/nfe/client-ruby/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/nfe/client-ruby/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/nfe/client-ruby/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/nfe/client-ruby/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/nfe/client-ruby/compare/v0.3.2...v1.0.0
[0.3.2]: https://github.com/nfe/client-ruby/releases/tag/v0.3.2
