# Proposal: fix-emission-retry-safety

## Why

A issue nfe/client-ruby#20 mostrou que o SDK pode emitir nota em duplicidade. Quando o chamador passa `idempotency_key:`, o `RetryingTransport` trata o `POST` de emissão como idempotente. Ele reenvia o pedido até 3 vezes em 429, 5xx e erro de rede, inclusive timeout de leitura. A API não deduplica: ela ignora o header `Idempotency-Key`, e o SDK nem envia o header. A API também pode criar a nota e mesmo assim responder 5xx (o SDK PHP registra esse caso como confirmado ao vivo).

Resultado: até 4 envios em cerca de 127 s (`timeout: 30`, `max_retries: 3`). Se o chamador seguir o padrão "rescue + mesma chave" que a doc e a skill ensinam, são até 8 envios por venda.

## What Changes

- Para `POST`, a regra de retentativa passa a ser a do SDK Python. Um `POST` só é repetido quando a falha prova que o pedido não saiu do cliente (a conexão não abriu). O `POST` não é repetido em 429, 5xx, timeout de leitura ou conexão resetada. A chave deixa de mudar a regra. A regra vale para todo `POST` do SDK, não só para emissão. `GET`, `HEAD`, `PUT` e `DELETE` continuam como hoje.
- `Request#idempotent?` passa a depender só do método HTTP.
- **API pública nova**: `Nfe::ApiConnectionError#phase`, com o valor `:not_established` ou `:maybe_sent` (padrão `:maybe_sent`). `Nfe::TimeoutError` herda o atributo, e `#to_h` o inclui. Com ele, o chamador sabe se pode reenviar ou se precisa conciliar antes.
- O `NetHttp` define a fase pelo ponto da falha. Erro ao abrir a conexão (`start`) é `:not_established`, inclusive um proxy que recusa o túnel `CONNECT`. Erro durante a troca (`request`) é `:maybe_sent`.
- Todo `POST` passa a usar uma conexão nova, fora do pool, com `Connection: close`, fechada depois do uso. Assim, `:not_established` nunca marca um pedido cujos bytes podem ter saído.
- O header `Idempotency-Key` passa a ser enviado quando há chave.
  - Uma chave vazia equivale a não ter chave.
  - Uma chave com caractere de controle (CR, LF, NUL e outros) levanta `Nfe::InvalidRequestError` antes do envio.
  - A API ignora o header hoje, e a doc passa a dizer isso.
- **Correção de carona**: a linha de log da falha final deixa de gravar os primeiros 256 bytes do corpo da resposta (`retrying_transport.rb:125`). Esse log viola o requisito "Request and response bodies are never logged by default" e é risco de LGPD, porque o corpo pode trazer CNPJ ou CPF.
- Corrigir todo texto que ensina o padrão perigoso:
  - o YARD dos 5 recursos de emissão, de `Request`, de `RetryingTransport`, do contrato `Transport` e de `max_retries`;
  - o `README.md`, inclusive o exemplo de `rescue Nfe::RateLimitError; retry` sobre `create`, e o `MIGRATION.md`;
  - `docs/errors.md`, `docs/configuration.md`, `docs/recursos/*-invoices.md` e `docs/recursos/rtc.md`;
  - a skill `nfeio-ruby-sdk`;
  - o bloco B de `samples/smoke_write.rb`, cujo teste "chave reusada → mesma NF-e" deixa de fazer sentido.
- CHANGELOG e release 1.2.0.

## Capabilities

### New Capabilities

_(nenhuma)_

### Modified Capabilities

- `http-transport`:
  - a retentativa passa a seguir o método e a fase da falha, e o requisito do `RetryingTransport` é renomeado;
  - `Request#idempotent?` deixa de considerar a chave;
  - `Nfe::ApiConnectionError` passa a carregar a fase da falha;
  - o `POST` sai do pool de conexões;
  - o `Client` passa a enviar o header `Idempotency-Key` e a validar a chave, e a chave não muda a regra;
  - o requisito "POST is not auto-retried even with an idempotency key available" sai, e entra "POST is retried only when the request never left the client".
- `invoice-resources`: o requisito "Emission methods accept an idempotency key and per-call request options" deixa de prometer deduplicação no servidor e deixa de ensinar "reenviar com a mesma chave".
- `rtc-invoice-emission`: os dois requisitos de emissão RTC deixam de dizer "for safe retries" e passam a seguir a regra do `http-transport`.

## Impact

- **Código**:
  - `lib/nfe/http/request.rb`, `lib/nfe/http/retrying_transport.rb`, `lib/nfe/http/net_http.rb` e `lib/nfe/http/transport.rb` (só YARD);
  - `lib/nfe/errors.rb`, `lib/nfe/client.rb` (`build_request`) e `lib/nfe/configuration.rb` (só YARD);
  - o YARD em `lib/nfe/resources/{service_invoices,service_invoices_rtc,product_invoices,product_invoices_rtc,consumer_invoices}.rb`;
  - o RBS em `sig/nfe/errors.rbs` e `sig/nfe/http/*.rbs`.
- **Testes**:
  - inverter os 2 testes que fixam o bug: `spec/nfe/http/retrying_transport_spec.rb:108` e `spec/nfe/http/request_spec.rb:75`;
  - criar testes novos para a tabela de retentativa, para a fase no `NetHttp` (com servidor TCP local) e para o header nas emissões;
  - criar no bloco A de `samples/smoke_write.rb` uma sonda ao vivo, sem escrita, que prova que a borda da API aceita o header (D8 do design).
- **Comportamento**:
  - Quem passa `idempotency_key:` deixa de ter o `POST` repetido. Na primeira falha que pode ter chegado à API, o erro sobe com a fase.
  - Todo `POST` sai do pool e passa a ser repetido quando a conexão não abriu. Isso vale para emissão, inutilização, cadastros (empresa, pessoas, inscrição estadual, webhook), upload de certificado, cálculo de tributos e manifestação. Antes, um `POST` sem chave nunca era repetido.
  - Os `GET` não mudam.
  - Custo: um handshake TCP+TLS a mais por `POST`. O caso mais sensível é `tax_calculation.calculate`, que não tem efeito colateral e pode ter volume alto.
- **SemVer**: minor (1.2.0), porque `#phase` é API pública nova. Só a correção caberia num patch, como a issue pedia.
- **Compatibilidade**:
  - Uma chave com caractere de controle passa a falhar antes do envio, com `Nfe::InvalidRequestError`. Hoje essa chave é aceita e não é enviada. Se fosse enviada, CR ou LF fariam o `net/http` levantar `ArgumentError`.
  - Uma chave vazia vira "sem header".
  - Esta versão não impõe limite de tamanho à chave.
- **Fora de escopo** (cada item vai para uma change própria):
  - conciliação por `externalId`, com `service_invoices.find_by_external_id` sobre a rota NFS-e `/external/{id}`;
  - regra de retentativa por operação para `PUT` e `DELETE` que não são idempotentes na prática (`send_correction_letter`, `cancel`), junto com o retry interno do `Net::HTTP` nesses métodos;
  - pool e retentativa completa para `POST` sem efeito colateral, como `tax_calculation.calculate`;
  - o bug pré-existente em que `Configuration#proxy` e `#ca_path` não chegam ao `NetHttp` (`client.rb:194-199`).
- **Ordem de release**: lançar esta change antes de `fix-certificate-status-contract` e de `fix-file-resource-downloads`. A `fix-file-resource-downloads` também altera `invoice-resources`, mas em outros requisitos, então não há conflito.
- **Relacionado**: nfe/client-nodejs#62 registra o mesmo risco no SDK Node, onde ele existe mesmo sem chave.
