# Proposal: fix-api-key-header

## Why

A issue nfe/client-ruby#24 mostrou que o SDK envia a chave de API só no cabeçalho `X-NFE-APIKEY`, que a documentação pública não cita. A [página de autenticação](https://nfe.io/docs/documentacao/nossa-plataforma/chaves-de-autenticacao/) mostra `Authorization: SUA_CHAVE`, sem prefixo. As specs públicas também declaram o `Authorization`. A API aceita o `X-NFE-APIKEY` hoje, mas sem contrato. Se ela deixar de aceitá-lo, todos os recursos do SDK param ao mesmo tempo. A issue irmã nfe/client-nodejs#65 trata o mesmo cabeçalho no SDK Node.

Aqui a troca não fecha vazamento. O SDK Ruby não segue redirect, então a chave não sai do host da API. O motivo da troca é seguir o contrato documentado.

## What Changes

- `Nfe::Client` envia a chave no `Authorization`, sem prefixo, em todo pedido e para os 6 hosts. Nenhum pedido leva `X-NFE-APIKEY`. A troca fica numa linha só (`default_headers`). Essa linha cobre todos os recursos, as duas chaves (`api_key` e `data_api_key`) e a chave de `Nfe::RequestOptions#api_key`.
- Regra dos cabeçalhos de credencial em `headers:` do `Client#request`:
  - as entradas `Authorization` e `X-NFE-APIKEY`, com o nome em qualquer grafia, como String ou Symbol, viram uma entrada só, `"Authorization"`;
  - a prioridade é: o `Authorization` de `headers:`, depois o `X-NFE-APIKEY` de `headers:`, depois a chave resolvida (a de `RequestOptions#api_key` ou a da família);
  - quem passa `X-NFE-APIKEY` em `headers:` continua trocando a chave, como hoje. O pedido leva uma credencial só, e o `Request#headers` mostra o mesmo valor do fio.
- O YARD do `Client#request` documenta a regra e recomenda `request_options:` para trocar a chave.
- `docs/configuration.md` documenta o cabeçalho.
- Testes: os testes que conferem a chave enviada passam a ler o `Authorization`. Testes novos cobrem as 6 famílias de host, a regra dos cabeçalhos de credencial, o fio e o log.
- CHANGELOG e release patch 1.2.2. Nenhum método, classe ou opção muda.

### Fora do escopo

- A credencial com token Bearer (JWT), que algumas specs declaram.
- O `X-NFEIO-APIKEY`, que o texto de duas specs públicas cita.
- Enviar os dois cabeçalhos, ou enviar a chave na query (`apikey`).
- Corrigir os downloads de PDF e XML da NFS-e, que levantam `Nfe::InvalidRequestError` com o 302. Fica para uma change própria, que não pode levar a chave para a outra origem.
- Deprecar o `X-NFE-APIKEY` em `headers:`. Pelo SemVer, uma deprecação pede release minor.
- Backport para versões anteriores.
- O `Nfe::Http::Redactor`. Ele já redige o `authorization` e continua redigindo o `x-nfe-apikey`.

## Capabilities

### New Capabilities

_(nenhuma)_

### Modified Capabilities

- `http-transport`: os requisitos "API key authentication header" e "Per-call request option overrides" passam a exigir o `Authorization`, sem prefixo. Os pedidos do `Client` deixam de levar o `X-NFE-APIKEY`.
- `client-core`: o requisito "Low-level request escape hatch" ganha a regra dos cabeçalhos de credencial em `headers:`.

## Impact

- **Código**: `lib/nfe/client.rb` e `sig/nfe/client.rbs`.
- **Testes**: `spec/nfe/client_spec.rb`, `spec/nfe/client_request_options_spec.rb`, `spec/nfe/http/net_http_spec.rb`, `spec/nfe/http/retrying_transport_spec.rb` e as specs de 5 recursos (`consumer_invoices`, `product_invoices`, `product_invoices_rtc`, `service_invoices` e `service_invoices_rtc`). O `redactor_spec.rb` e o `errors_spec.rb` não mudam, porque testam a redação.
- **Docs**: `docs/configuration.md` e o CHANGELOG.
- **Comportamento**:
  - A API pública do SDK não muda.
  - O pedido muda no fio: a chave sai no `Authorization`. Três casos podem notar a troca: testes com stub que conferem o nome do cabeçalho (WebMock, VCR); filtros de log, de proxy ou de cassete que procuram o nome `X-NFE-APIKEY`; e gateways próprios, configurados em `base_url_overrides` ou em `RequestOptions#base_url`.
  - Quem passa `X-NFE-APIKEY` em `headers:` do `Client#request` não vê mudança no resultado, a não ser que passe também um `Authorization` nil no mesmo pedido.
  - Um `Authorization` com valor nil em `headers:` passa a contar, e o pedido sai sem credencial. Até a 1.2.1, ele não tirava a chave, que saía no `X-NFE-APIKEY` (design D4).
  - Com os dois cabeçalhos no mesmo pedido, a API seguiu o `Authorization` nos 3 hosts medidos em 15/12/2026 (`api.nfe.io`, `api.nfse.io` e `address.api.nfe.io`). Por isso, um `Authorization` passado em `headers:` já prevalecia. Agora ele sai sozinho.
