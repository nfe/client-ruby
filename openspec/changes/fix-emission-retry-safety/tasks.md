# Tasks: fix-emission-retry-safety (client-ruby)

Gate de teste usado abaixo: `docker compose run --rm ruby34 bundle exec rake` (`generate:check`, `spec`, `rubocop`, `steep`, `rbs`). Para uma tarefa isolada, rode só o arquivo de spec citado com `bundle exec rspec <arquivo>` no mesmo container.

## 1. Erro com fase (D4)

- [x] 1.1 Em `lib/nfe/errors.rb`, dar a `Nfe::ApiConnectionError` a constante `PHASES` (`:not_established`, `:maybe_sent`), o kwarg `phase:` (padrão `:maybe_sent`; valor fora de `PHASES` levanta `ArgumentError`), o leitor `#phase` e `#to_h` com `phase:`. Atualizar o YARD da classe. Verificar com exemplos novos em `spec/nfe/errors_spec.rb`: fase padrão, fase explícita, fase desconhecida → `ArgumentError`, `Nfe::TimeoutError` herda a fase, `#to_h` traz `phase:`.
- [x] 1.2 Atualizar `sig/nfe/errors.rbs`: a constante `PHASES: Array[Symbol]`, `attr_reader phase: Symbol` e `initialize` com `?phase: Symbol`. Verificar com `bundle exec rake rbs steep`.
- [x] 1.3 No contrato de `lib/nfe/http/transport.rb` (linhas 22-24), pedir que o transporte informe `phase:` ao levantar `Nfe::ApiConnectionError`, e dizer que sem fase vale `:maybe_sent`. Só YARD. Verificar lendo o trecho.

## 2. Request e regra de retentativa (D1, D5)

- [x] 2.1 Em `lib/nfe/http/request.rb`:
  - fazer `#idempotent?` depender só do método (`GET`/`HEAD`/`PUT`/`DELETE`);
  - reescrever o YARD de `#idempotent?` (linhas 57-60) e do parâmetro `idempotency_key` (linha 36): "informativo; o `Client` envia o header; a API ignora hoje; não muda a retentativa";
  - inverter `spec/nfe/http/request_spec.rb:75` para "is false for POST carrying an idempotency_key".

  Verificar com `spec/nfe/http/request_spec.rb`.
- [x] 2.2 Em `lib/nfe/http/retrying_transport.rb`:
  - no caminho de erro de rede, repetir quando `request.idempotent? || error.phase == :not_established`; o caminho de status fica como está;
  - reescrever o comentário da classe (linhas 5-12) com a tabela de D1;
  - incluir `phase=` nas linhas de log de retentativa e de falha final;
  - correção de carona (LGPD): tirar o corpo da resposta de `log_final_error` (linha 125), deixando só método, URL, status e `request_id`. O `request_id` vem dos mesmos headers que o `ErrorFactory` lê (`x-request-id` ou `x-correlation-id`, `error_factory.rb:43`), sem duplicar a lista. O método `truncate` (linhas 134-139) fica sem uso e sai;
  - atualizar `sig/nfe/http/retrying_transport.rbs`: tirar `truncate` (linha 23) e ajustar as assinaturas privadas que mudarem.

  Verificar com 2.3.
- [x] 2.3 Em `spec/nfe/http/retrying_transport_spec.rb`, inverter o exemplo da linha 108 para "does not retry a POST that carries an idempotency key" (503 → 1 chamada). Adicionar a tabela de D1:
  - `POST` + 429 → 1 chamada;
  - `POST` com chave + `Nfe::TimeoutError` `:maybe_sent` → 1 chamada, erro relançado com a mesma fase;
  - `POST` + `Nfe::ApiConnectionError` `:not_established` e depois 201 → 2 chamadas;
  - `POST` + `:not_established` em toda tentativa → `max_retries + 1` chamadas, erro final com `:not_established`;
  - `POST` + `Nfe::ApiConnectionError` sem fase → 1 chamada;
  - `GET` + `:maybe_sent` → repete;
  - uma resposta 500 cujo corpo traz um CNPJ não deixa o corpo no log de falha final, e a linha traz o `request_id` do header `x-request-id`.

  Verificar com `spec/nfe/http/retrying_transport_spec.rb`.

## 3. Transporte NetHttp (D2, D3)

- [x] 3.1 Em `lib/nfe/http/net_http.rb`, separar o `#call`.
  - Pedido idempotente: segue o caminho com pool de hoje e passa a acompanhar a fase. Um erro ao abrir uma conexão nova em `checkout` é `:not_established`; um erro em `request` é `:maybe_sent`.
  - Pedido não idempotente: abre uma conexão própria (`build_connection`, `apply_timeouts`, `start`, `request`) e envia `Connection: close`. O `discard` fecha a conexão no `ensure`, e ela nunca volta ao pool.
  - Os dois caminhos levantam `Nfe::TimeoutError`/`Nfe::ApiConnectionError` com `phase:` e mantêm as classes tratadas e a `cause`.
  - Um `Net::ProtocolError` vindo de `start` (proxy que recusa o `CONNECT`) vira `Nfe::ApiConnectionError` com `:not_established`.
  - Reescrever o comentário da classe (linhas 11-28).

  Verificar com 3.3.
- [x] 3.2 Atualizar `sig/nfe/http/net_http.rbs` com os métodos privados novos. Verificar com `bundle exec rake rbs steep`.
- [x] 3.3 Em `spec/nfe/http/net_http_spec.rb`, usar um `TCPServer` local (`127.0.0.1`, porta 0):
  - porta fechada + `POST` → `Nfe::ApiConnectionError` com `:not_established`;
  - servidor que aceita, lê e não responde, com `read_timeout` curto + `POST` → `Nfe::TimeoutError` com `:maybe_sent`;
  - `Net::OpenTimeout` em `start` (stub) → `Nfe::TimeoutError` com `:not_established`;
  - `Net::HTTPClientException` em `start` (stub do proxy que recusa o túnel) → `Nfe::ApiConnectionError` com `:not_established`;
  - contagem de conexões: `GET`, `GET` → 1; `GET`, `POST`, `POST` → 3; cada `POST` leva `Connection: close`, e o servidor vê EOF no socket dele depois da resposta.

  A contagem precisa de um servidor com keep-alive, porque o `CannedHttpServer` atual (linha 77) responde `Connection: close`. Verificar com `spec/nfe/http/net_http_spec.rb`.

## 4. Header Idempotency-Key (D6)

- [x] 4.1 Em `lib/nfe/client.rb` (`build_request`), tratar a chave antes de montar o `Request`:
  - `nil` ou `""` não geram header;
  - uma chave cujo `to_s` contém `[[:cntrl:]]` levanta `Nfe::InvalidRequestError`;
  - sem limite de tamanho;
  - nos demais casos, fazer o merge de `"Idempotency-Key" => key.to_s` sobre os headers padrão e os do chamador.

  Atualizar `sig/nfe/client.rbs` se surgir método privado. Verificar com 4.2.
- [x] 4.2 Nos specs do client (`spec/nfe/client_spec.rb` ou `spec/nfe/client_request_options_spec.rb`), cobrir:
  - o header presente com chave;
  - nenhum header com `nil` e com `""`;
  - `"a\r\nb"` e `"a\u0000b"` → `Nfe::InvalidRequestError`, sem nenhum pedido no `FakeTransport`;
  - chave de 300 caracteres → header enviado;
  - chave `42` (Integer) → header `"42"`;
  - um `Request` montado à mão com a chave só no membro sai sem header no `NetHttp`;
  - com logger e um `RetryingTransport` real sobre o `FakeTransport`, o log de início mostra o header como `[REDACTED]`.

  Verificar com o arquivo de spec escolhido.
- [x] 4.3 Nos specs de recurso, ao lado de cada `last_request.idempotency_key`, afirmar também `last_request.headers["Idempotency-Key"]`, inclusive o caso sem chave. Os pontos são:
  - `spec/nfe/resources/service_invoices_spec.rb:54-57`;
  - `spec/nfe/resources/consumer_invoices_spec.rb:60-62` e `:120-126`;
  - `spec/nfe/resources/product_invoices_spec.rb:48-52`;
  - `spec/nfe/resources/product_invoices_rtc_spec.rb:102-106`;
  - `spec/nfe/resources/service_invoices_rtc_spec.rb:89-98`.

  Verificar com `bundle exec rspec spec/nfe/resources`.
- [x] 4.4 Criar os cenários de aceite da issue #20 num nível de recurso, com um client cujo `build_transport` devolve um `RetryingTransport` real (`sleep_fn` nulo) sobre o `FakeTransport`:
  - NFC-e `create` com chave + `Nfe::TimeoutError` `:maybe_sent` → 1 pedido e o erro com `:maybe_sent`;
  - NF-e `create` com chave + 503 → 1 pedido e `Nfe::ServerError`;
  - `retrieve` com 503 e depois 200 → 2 pedidos e a nota devolvida;
  - NFS-e `create` + `Nfe::ApiConnectionError` `:not_established` e depois 202 → 2 pedidos e um `Pending`.

  Verificar com o arquivo de spec novo.

## 5. Texto: YARD, docs, skill e sample (D7, D8)

Para as tarefas desta seção, use duas verificações. As duas ignoram `docs/api/`, que é gerado pelo YARD e está no `.gitignore`.
- `grep -rn -i -E "mesma\**\s*chave|same key|retry-eligible|never auto-retr|(servidor|server) (deduplic|can dedup)|servidor deduplicar" lib/ README.md MIGRATION.md docs/*.md docs/recursos skills/`: revise cada linha devolvida. Nenhuma pode dizer que a mesma chave evita duplicidade ou que o servidor deduplica. "Mesma chave" só pode aparecer no reenvio depois de `:not_established`.
- `grep -rn -B15 -E '\bretry\s*$' README.md MIGRATION.md docs/*.md docs/recursos skills/ | grep -E '\.(create|create_with_state_tax|disable)\('`: precisa voltar vazio, ou seja, nenhum exemplo de emissão faz `retry`. Hoje ele acusa `README.md:326`, `MIGRATION.md:444`, `docs/errors.md:67`, `skills/nfeio-ruby-sdk/SKILL.md:187` e `skills/nfeio-ruby-sdk/references/error-handling-and-patterns.md:33`.

- [x] 5.1 Corrigir o YARD:
  - `lib/nfe/resources/consumer_invoices.rb:38-40` tem duas frases falsas ("never auto-retries" e "server deduplicate");
  - o `@param idempotency_key` em `service_invoices.rb`, `service_invoices_rtc.rb`, `product_invoices.rb`, `product_invoices_rtc.rb` e `consumer_invoices.rb` passa a dizer: enviada no header; a API ignora hoje; o SDK não repete `POST` que pode ter chegado à API; ver `Nfe::ApiConnectionError#phase`;
  - o `@param max_retries` em `lib/nfe/client.rb` e em `lib/nfe/configuration.rb:93` passa a dizer quais pedidos são repetidos.

  Verificar com as duas checagens da seção, aplicadas a `lib/`.
- [x] 5.2 No `README.md`:
  - criar uma seção de retentativa com a tabela de D1, `Nfe::ApiConnectionError#phase`, o padrão de D7 e a frase "a API ignora `Idempotency-Key` hoje";
  - corrigir o exemplo de "Tratamento de erros" (linhas 326-329), que faz `retry` de `create` em `Nfe::RateLimitError`.

  Verificar com as duas checagens da seção.
- [x] 5.3 No `MIGRATION.md`, corrigir o exemplo da seção 8 (linhas 444-446), que faz `retry` de `create` em `Nfe::RateLimitError`, e citar a mudança de regra da 1.2.0. Verificar com as duas checagens da seção.
- [x] 5.4 Corrigir `docs/`:
  - `docs/configuration.md:40`: dizer quais pedidos são repetidos;
  - `docs/errors.md`: o exemplo de `rescue` (linhas 66-90) segue D7; a seção "Validação client-side (fail-fast)" (linha 97) ganha a regra da chave; a seção "Erros de rede" (linha 132) ganha a fase;
  - reescrever os blocos `:::tip` de `docs/recursos/service-invoices.md:73-76`, `consumer-invoices.md:68-72` e `product-invoices.md:69-73`; o de NFS-e recomenda `externalId`, e os de NF-e e NFC-e recomendam série e número;
  - em `docs/recursos/rtc.md:49` e `:118-119`, adicionar uma nota.

  Verificar com as duas checagens da seção.
- [x] 5.5 Corrigir a skill `skills/nfeio-ruby-sdk`:
  - `SKILL.md:185-189` e `:278-280`;
  - `references/error-handling-and-patterns.md:32-72`: remover `retry_with_same_idempotency_key` e o exemplo "rescue + mesma chave", e escrever o padrão de D7 com a fase;
  - `references/service-invoices-and-polling.md:53`: trocar "opcional, mas recomendado" por um texto neutro e recomendar `externalId`;
  - `references/rtc-emission.md:49`.

  Verificar com as duas checagens da seção.
- [x] 5.6 Em `samples/smoke_write.rb`, aplicar D8:
  - no bloco A (linhas 104-121), criar a sonda do header. Para cada rota, chamar `$nfe.request(:post, family:, path:, body: "{", headers: { "Content-Type" => "application/json" })` duas vezes: sem `idempotency_key:` e com `idempotency_key: "smoke-#{SecureRandom.uuid}"`. Cada chamada deve levantar `Nfe::InvalidRequestError`, e as duas devem ter o mesmo `status_code` e o mesmo `title` no `response_body`;
  - as rotas são NF-e (`:cte`, `/v2/companies/{id}/productinvoices`) e NFC-e (`:cte`, `/v2/companies/{id}/consumerinvoices`), com `NFE_COMPANY_ID`, e NFS-e (`:main`, `/v1/companies/{id}/serviceinvoices`), com a primeira empresa em `environment == "Development"`, buscada com `$nfe.companies.list` em páginas de 50. A API recusa `pageCount` acima de 50 com HTTP 400, então `companies.list_each`, que usa 100, falha (bug à parte, issue #21, fora desta change). Sem essa empresa, a rota de NFS-e é pulada com aviso;
  - no bloco B (linhas 123-161), remover o check "idempotency-key reusado -> mesma NF-e" e manter o `create` com chave;
  - atualizar o comentário do arquivo (linhas 5-13) e o do bloco B.

  Verificar com `ruby -c samples/smoke_write.rb` e `bundle exec rubocop samples/smoke_write.rb` no container. A execução contra a API fica em 6.4.

## 6. Release

- [x] 6.1 Mudar `lib/nfe/version.rb` para `"1.2.0"` e ajustar `spec/nfe/version_spec.rb`, que fixa a versão. Verificar com `spec/nfe/version_spec.rb`.
- [x] 6.2 No `CHANGELOG.md`, transformar a seção `[Não lançado]` em `[1.2.0]`, com referência a nfe/client-ruby#20:
  - **Corrigido**: a retentativa de `POST`; o header `Idempotency-Key`, que passa a ser enviado; o log de falha final, que deixa de gravar o corpo da resposta;
  - **Adicionado**: `Nfe::ApiConnectionError#phase`;
  - **Alterado**: todo `POST` em conexão própria, repetido só quando a conexão não abriu; a chave vazia vira "sem header"; a chave com caractere de controle levanta `Nfe::InvalidRequestError`.

  Verificar lendo a seção.
- [x] 6.3 Rodar o gate completo nos três Rubies: `docker compose run --rm ruby32 bundle exec rake`, depois `ruby33` e `ruby34`. Verificar que os três passam.
- [x] 6.4 Rodar `docker compose run --rm ruby34 ruby samples/smoke_write.rb`, sem `SMOKE_WRITE`, contra a conta de teste do `samples/.env`. Assim só o bloco A roda, e ele não grava documento. O bloco B grava uma NF-e de teste: rode-o só com autorização do usuário.

  Verificar no output que a sonda de D8 passa nas três rotas (NFS-e, NF-e e NFC-e), com o mesmo 400 sem e com `Idempotency-Key`, e que os checks 401, 404 e 422 continuam passando. Uma divergência na sonda bloqueia o release.
- [ ] 6.5 Rodar `openspec validate fix-emission-retry-safety --strict`. Depois, com o aval do usuário, abrir o PR com "Closes #20". Verificar que a validação passa e que o PR cita a issue.
