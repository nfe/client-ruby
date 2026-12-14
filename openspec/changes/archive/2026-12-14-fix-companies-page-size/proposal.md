# Proposal: fix-companies-page-size

## Why

A issue nfe/client-ruby#21 mostrou que 7 métodos de `companies` falham no primeiro pedido contra a API real. O SDK pede 100 empresas por página, mas o `GET /v1/companies` só aceita `pageCount` de 2 a 50 e responde HTTP 400 fora dessa faixa.

O erro também esconde o motivo. A API manda a explicação como string JSON (`"pageCount must be between 1 and 50"`), e o `Nfe::ErrorFactory` só lê a mensagem de um objeto JSON. Por isso, o chamador vê só "API request failed with HTTP 400". O mesmo defeito esconde o motivo de outros 400, como o do `externalId` repetido na NFS-e, visto ao vivo em 14/12/2026.

## What Changes

- `Nfe::Resources::Companies` passa a usar páginas de 50, numa constante só:
  - 50 é o padrão de `page_count` em `list`;
  - `list_each` pede páginas de 50 e para na primeira página com menos de 50 itens;
  - `list_all`, `find_by_tax_number`, `find_by_name`, `get_companies_with_certificates` e `get_companies_with_expiring_certificates` passam por `list_each` e herdam o valor.
- `Nfe::ErrorFactory`: quando o corpo do erro é uma string JSON, a string vira a mensagem do erro. Ela passa pela mesma sanitização de hoje: limite de tamanho e remoção de caracteres de controle.
- YARD: `list` documenta a faixa aceita (2 a 50) e o HTTP 400 fora dela; `list_all` troca 100 por 50.
- Docs: trocar 100 por 50 em `docs/recursos/companies.md`, `MIGRATION.md` e na skill (`references/data-services-and-lookups.md`).
- Samples:
  - o smoke de leitura chama `companies.list` sem argumentos e `companies.list_each`, para cobrir o padrão contra a API real;
  - o smoke de escrita volta a usar `companies.list_each` e perde a paginação manual que contornava o bug.
- CHANGELOG e release 1.2.1. Hoje o padrão de 100 sempre falha, então trocar para 50 não muda nenhuma chamada que funciona.

### Fora do escopo

- Validar `page_count` no cliente antes do envio. O OpenAPI não declara a faixa, e a API pode mudá-la. Com a mensagem corrigida, o chamador vê o motivo do 400.
- Corrigir a API (a mensagem cita 1, mas a API também recusa 1) e declarar a faixa no OpenAPI.
- O contrato de status do certificado, que fica para outra change.

## Capabilities

### New Capabilities

_(nenhuma)_

### Modified Capabilities

- `entity-resources`: o requisito "Companies CRUD with response unwrapping" passa a fixar páginas de 50 no padrão de `list` e em `list_each`, e o cenário "list_all auto-paginates" deixa de exigir `page_count: 100`.
- `http-transport`: o requisito "ErrorFactory maps status and body to typed errors" passa a ler a mensagem de um corpo que é string JSON.

## Impact

- **Código**: `lib/nfe/resources/companies.rb`, `lib/nfe/error_factory.rb` e `sig/nfe/resources/companies.rbs`.
- **Testes**: `spec/nfe/resources/companies_spec.rb` e `spec/nfe/error_factory_spec.rb`.
- **Samples**: `samples/smoke_readonly.rb` e `samples/smoke_write.rb`.
- **Docs**: `docs/recursos/companies.md`, `MIGRATION.md`, a skill `nfeio-ruby-sdk` e o CHANGELOG.
- **Comportamento**:
  - Os 7 métodos que hoje falham com os valores padrão passam a devolver dados.
  - Quem passa `page_count` explícito não muda: o SDK envia o valor como recebeu.
  - Todo erro cujo corpo é uma string JSON passa a trazer a mensagem da API, no lugar de "API request failed with HTTP <status>".
