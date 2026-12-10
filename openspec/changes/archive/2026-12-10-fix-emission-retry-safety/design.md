# Design: fix-emission-retry-safety

## Context

A motivação está em `proposal.md` (Why). Aqui fica só o estado atual que molda a solução.

**Onde o bug mora**

- `Nfe::Http::Request#idempotent?` (`lib/nfe/http/request.rb:61-65`) devolve `true` para qualquer pedido com `idempotency_key`.
- `RetryingTransport#retry_again?` (`lib/nfe/http/retrying_transport.rb:79-81`) usa só esse teste. Com ele, um `POST` com chave é repetido em 429, 5xx e em todo `Nfe::ApiConnectionError`, inclusive em timeout de leitura.
- O header nunca sai. `Client#build_request` (`lib/nfe/client.rb:151-167`) guarda a chave só no membro `Request#idempotency_key`, e `NetHttp#build_net_request` (`lib/nfe/http/net_http.rb:119-125`) copia só `request.headers`.
- `NetHttp#call` levanta `Nfe::TimeoutError` e `Nfe::ApiConnectionError` sem dizer em que ponto a falha aconteceu.

**O que o `Net::HTTP` faz por dentro**

Conferido nas imagens Docker do projeto: Ruby 3.2.11 e 3.3.11 (net-http 0.4.1) e Ruby 3.4.9 (net-http 0.6.0). As três se comportam igual.

- Numa conexão do pool que já trocou um pedido, `#request` pode reconectar por dentro (`begin_transport`). Isso acontece quando o socket fechou, quando o keep-alive venceu, ou quando o teste `wait_readable(0) && eof?` dá verdadeiro. Assim, um erro de conexão (fase 1) pode sair da chamada de troca (fase 2).
- Numa conexão recém-aberta, isso não acontece. O `connect` zera `@last_communicated`, e o `begin_transport` só roda os testes de keep-alive e de EOF quando `@last_communicated` existe.
- `OpenSSL::SSL::SSLError` e `Errno::ETIMEDOUT` aparecem nas duas fases. A classe da exceção não diz a fase.
- Com proxy (o `Net::HTTP` lê o proxy das variáveis de ambiente), o túnel `CONNECT` acontece dentro de `start`. Uma resposta diferente de 2xx levanta uma subclasse de `Net::ProtocolError` (`HTTPClientException`, `HTTPFatalError` ou `HTTPRetriableError`). Hoje essas exceções escapam do `NetHttp` sem tradução.
- O `Net::HTTP` repete por conta própria, uma vez, os métodos de `IDEMPOTENT_METHODS_` (`GET`, `HEAD`, `PUT`, `DELETE`, `OPTIONS`, `TRACE`). Ele nunca repete `POST`.

**Referência**: o SDK Python (`src/nfeio/_core/retry.py` e `transport.py`) resolve o mesmo problema com duas peças. A falha carrega a fase (`FailurePhase`), e o `POST` sempre abre uma conexão nova (`_REUSABLE_METHODS` exclui `POST`).

## Goals / Non-Goals

**Goals:**

- `:not_established` só marca um `POST` quando nenhum byte do pedido pode ter sido escrito.
- Nenhum `POST` é reenviado depois de poder ter chegado à API, com ou sem chave.
- A chave vai de fato para o fio, em qualquer transporte, e continua mascarada nos logs.
- O chamador recebe a fase no erro e decide entre reenviar e conciliar.

**Non-Goals:**

- Conciliação por `externalId` (`service_invoices.find_by_external_id`, rota NFS-e `/external/{id}`). Fica para uma change própria.
- Regra por operação para `PUT`/`DELETE` que não são idempotentes na prática (`send_correction_letter`, `cancel`), e o retry interno do `Net::HTTP` nesses métodos.
- Pool e retentativa completa para `POST` sem efeito colateral, como `tax_calculation.calculate`.
- O bug pré-existente em que `Configuration#proxy` e `#ca_path` não chegam ao `NetHttp` (`client.rb:194-199`).
- Mudar os padrões de `max_retries`, `timeout` ou `open_timeout`.
- Atributos `outcome_unknown` e `external_id` no erro, como no SDK Python.
- Mudar `ErrorFactory.from_network_error`. Ele continua devolvendo erros com a fase padrão, `:maybe_sent`.

## Decisions

### D1 — Regra de retentativa por método e fase

| Método | 429 | 5xx | conexão não abriu (`:not_established`) | talvez enviado (`:maybe_sent`) |
|---|---|---|---|---|
| GET, HEAD, PUT, DELETE | repete | repete | repete | repete |
| POST, com ou sem chave | não | não | repete | não |

A linha do `POST` é a do SDK Python. Para os métodos idempotentes, o Ruby mantém o conjunto de status de hoje: 429 e todo 5xx. O Python usa 408, 429, 500, 502, 503 e 504. A chave não participa da regra.

*Alternativa rejeitada*: nunca repetir `POST`. É mais simples, mas descumpre o escopo da issue #20 ("`POST` + falha de conexão antes do envio → repete") e joga para o chamador uma falha que o SDK sabe tratar.

*Alternativa rejeitada*: repetir `POST` em 429, como faz o SDK PHP. O cliente não consegue provar onde o 429 nasceu, e a infraestrutura da API pode mudar sem aviso ao SDK. A origem do 429 hoje foi conferida e não muda esta decisão (ver Open Questions).

### D2 — A fase vem do ponto da falha, não da classe da exceção

O `NetHttp#call` acompanha a fase numa variável local:

```
POST (conexão própria)
  Net::HTTP.new ─▶ http.start ─────────────────▶ http.request ──────────▶ Response
                   DNS, TCP, TLS, proxy CONNECT   escreve e lê
  falha aqui  ⇒  :not_established            falha aqui  ⇒  :maybe_sent
```

- A fase começa em `:not_established`. Ela passa a `:maybe_sent` logo antes de `http.request`.
- O `rescue` levanta `Nfe::TimeoutError` ou `Nfe::ApiConnectionError` com `phase:`. As classes tratadas hoje continuam as mesmas, e a `cause` continua preservada.
- Uma classe entra no `rescue`: `Net::ProtocolError`, só quando vem de `start`. É o caso do proxy que recusa o túnel, e o erro sai como `Nfe::ApiConnectionError` com `:not_established`.
- No caminho com pool (métodos idempotentes), um erro em `checkout` ao abrir uma conexão nova é `:not_established`. Um erro dentro de `request` é `:maybe_sent`, mesmo quando o `Net::HTTP` reconectou por dentro. Essa imprecisão não tem custo, porque métodos idempotentes repetem nas duas fases.

*Alternativa rejeitada*: classificar pela classe (`Errno::ECONNREFUSED`, `Net::OpenTimeout`, `SocketError` ⇒ `:not_established`). `SSLError` e `ETIMEDOUT` são ambíguos, e a reconexão dentro de `#request` faz um erro de conexão sair da fase de troca.

*Alternativa rejeitada*: ler a mensagem `"Failed to open TCP connection"`. Depende de texto interno do `net/http`.

### D3 — Todo `POST` numa conexão própria, fora do pool

Para pedidos não idempotentes, o `NetHttp` cria uma conexão nova:

- `build_connection`, `apply_timeouts`, `start` e `request`, com o header `Connection: close`;
- no `ensure`, o `discard` já existente fecha a conexão. Ele só chama `finish` quando a conexão abriu, então não troca o erro original por um `IOError`;
- a conexão nunca volta ao pool.

O caminho com pool dos métodos idempotentes não muda.

**Garantia**: `:not_established` nunca marca um pedido cujos bytes podem ter saído. O `start` só conecta (TCP, TLS e o túnel do proxy), e numa conexão nova o `request` não reconecta por dentro (ver Context). O inverso não vale: `:maybe_sent` pode ser conservador. Um servidor que fecha a conexão logo depois do `accept` gera `ECONNRESET` dentro de `request`; o pedido não foi processado, mas o SDK não tem como provar isso. Conferido no Docker.

**Escopo**: a regra vale para todo `POST`. Além da emissão, ela atinge inutilização, cadastros (empresa, pessoas, inscrição estadual, webhook), upload de certificado, cálculo de tributos e manifestação. Esses `POST`s passam a ser repetidos em `:not_established`; antes, sem chave, não eram repetidos nunca.

*Alternativa rejeitada*: manter o `POST` no pool e confiar no teste de EOF do `begin_transport`. O teste reduz o risco de conexão velha, mas sobra uma condição de corrida, e a reconexão interna continua escondendo a fase.

*Alternativa rejeitada*: desligar o keep-alive de todo o transporte. Isso penaliza o polling por `GET`, que é o tráfego dominante.

*Alternativa adiada*: deixar recursos sem efeito colateral (`tax_calculation.calculate`) declararem o `POST` como idempotente, com pool e retentativa completa. Fica para uma change própria (Non-Goals).

### D4 — `Nfe::ApiConnectionError#phase` como API pública

```ruby
class ApiConnectionError < Error
  PHASES = %i[not_established maybe_sent].freeze
  attr_reader :phase

  def initialize(message = nil, phase: :maybe_sent, **)
    raise ArgumentError, "unknown phase: #{phase.inspect}" unless PHASES.include?(phase)

    super(message, **)
    @phase = phase
  end

  def to_h = super.merge(phase: phase)
end
```

- `Nfe::TimeoutError` herda o atributo.
- O vocabulário é o do SDK Python (`not_established` e `maybe_sent`), para os SDKs falarem a mesma língua.
- O padrão `:maybe_sent` é o lado seguro. Um transporte customizado que não informa a fase nunca destrava a retentativa de um `POST`.
- O contrato em `lib/nfe/http/transport.rb` passa a pedir que o transporte informe `phase:`.

*Alternativa rejeitada*: fase `@api private` (permitiria um patch 1.1.1). O chamador precisa da fase para decidir entre reenviar e conciliar, e esse é o caso da RFP de NFC-e que originou a issue.

*Alternativa rejeitada*: duas classes novas (`ConnectionNotEstablishedError`/`RequestMaybeSentError`, no estilo do PHP). Elas mudam a hierarquia de `rescue` e aumentam a superfície.

*Adiado*: predicados `#not_established?` e `#maybe_sent?`. Podem entrar depois, sem quebra.

### D5 — `RetryingTransport` com a regra de D1

- Para status (429 e 5xx), o transporte repete só quando `request.idempotent?`. O teste em si não muda; o que muda é que `#idempotent?` agora depende só do método.
- Para erro de rede, o transporte repete quando `request.idempotent? || error.phase == :not_established`, sempre dentro de `max_retries`.
- As linhas de log de retentativa e de falha final passam a incluir `phase=`.
- **Correção de carona**: `log_final_error` (`retrying_transport.rb:125`) hoje grava 256 bytes do corpo da resposta. Isso viola o requisito "Request and response bodies are never logged by default" e é risco de LGPD. A linha passa a ter só método, URL, status e `request_id`. O spec não muda, porque o código passa a cumpri-lo.

### D6 — O `Client` envia o header e valida a chave

- O `build_request` faz o merge de `"Idempotency-Key" => key.to_s` depois dos headers padrão e dos headers do chamador.
- Com o header em `request.headers`, todo transporte o envia, inclusive um transporte customizado. O `Redactor` o mascara nos logs, como já faz.
- O membro `Request#idempotency_key` fica só como informação, para inspeção e para os testes. Um transporte envia só `#headers`. Um `Request` montado à mão, com a chave no membro e sem o header, sai sem header.
- Regras da chave:
  - `nil` ou `""` não geram header;
  - uma chave com caractere de controle (`[[:cntrl:]]`: CR, LF, NUL, TAB e outros) levanta `Nfe::InvalidRequestError` antes de qualquer HTTP. É a mesma classe que o `IdValidator` usa para validação no cliente;
  - não há limite de tamanho nesta versão;
  - o `to_s` mantém em runtime uma chave `Integer`, mas o tipo documentado continua `String` (RBS `String?`).

*Alternativa rejeitada*: copiar a chave para o header em `NetHttp#build_net_request`. Um transporte customizado não enviaria o header, e o log de início não o mostraria.

*Alternativa rejeitada*: validar em `Http::Request#initialize`. O `Request` é um value object de baixo nível, usado direto por testes e transportes. O `build_request` é o ponto único de entrada das chamadas de recurso.

*Alternativa rejeitada*: o limite de 1 a 255 caracteres do SDK Python. O `net/http` aceita `""` e valores longos, a API ignora o header, e o limite quebraria numa minor quem hoje passa uma chave longa. Só CR e LF fazem o `net/http` levantar `ArgumentError`; os outros caracteres de controle entram na regra para dar um erro claro antes do envio.

*Alternativa rejeitada*: tirar o header desta change. A issue #20 pede que a doc diga que a chave é enviada. Com a validação mínima, o único modo de falha novo é a chave com caractere de controle. A sonda de D8 mostrou que a borda da API aceita o header.

### D7 — O padrão que a doc e a skill passam a ensinar

Depois de um erro numa emissão:

- `Nfe::ApiConnectionError` com `phase == :not_established`: o pedido não saiu, e o SDK já repetiu dentro de `max_retries`. O chamador pode reenviar o mesmo payload, com a mesma chave.
- `Nfe::ApiConnectionError` com `:maybe_sent` (inclusive `Nfe::TimeoutError`), `Nfe::ServerError` ou `Nfe::RateLimitError`: a nota pode existir. O chamador não deve reenviar sem conciliar.
- Para que um reenvio indevido seja recusado em vez de virar outra nota:
  - NF-e e NFC-e: informe série e número no payload. A reserva de número da API ou a SEFAZ (cStat 539) recusa o reenvio da mesma venda.
  - NFS-e: envie `externalId`. A API recusa um `externalId` repetido com `400 "service invoice with external id (…) already exists"`, confirmado ao vivo pelo SDK PHP (`client-php`, `src/Resource/ServiceInvoicesResource.php:281`). A busca por `externalId` virá na change de conciliação.
- Nenhum exemplo de emissão mostra `retry` depois de `Nfe::RateLimitError`, `Nfe::ServerError` ou `:maybe_sent`. Isso inclui o exemplo de `README.md:326-329` e de `MIGRATION.md:444-446`.
- O texto não pode afirmar que o servidor deduplica pela chave. A chave fica documentada como "enviada; ignorada pela API hoje".

### D8 — Sonda ao vivo do header, sem escrita

A sonda prova que a borda da API deixa o header `Idempotency-Key` chegar ao serviço de emissão (regra do projeto: o contrato vem do spec mais a sonda ao vivo). Ela não grava nenhum documento.

- **Método**: enviar a cada rota de emissão um `POST` com corpo JSON malformado (`{`), uma vez sem e uma vez com o header.
  - O framework da API recusa o corpo na desserialização, com 400 (ProblemDetails), antes de executar a rota. Nada é gravado.
  - O mesmo 400 nos dois casos prova que a borda deixou o header passar. Uma borda que recusasse o header responderia antes do serviço, com outro status ou outro corpo.
- **Resultado em 2026-12-09**: o mesmo 400 do serviço, sem e com o header, nas três rotas de emissão: NFS-e (`api.nfe.io`), NF-e e NFC-e (`api.nfse.io`). Os recursos RTC usam as mesmas rotas. Para NFS-e, o resultado substitui a evidência indireta do SDK PHP, cuja sonda de 2026-07-05 não detalha o host (`client-php`, `src/Http/RequestOptions.php` e `src/Resource/ServiceInvoicesResource.php:45`).
- **No projeto**: a sonda entra no bloco A de `samples/smoke_write.rb`, que roda sempre.
  - Ela envia pelo `Client#request`, para provar o header que o próprio SDK monta (D6). O método é `@api private`, mas nenhum recurso envia um corpo malformado.
  - Ela compara o `status_code` e o `title` do ProblemDetails das duas respostas, não só a classe do erro. Um 400 da borda também viraria `Nfe::InvalidRequestError`.
  - NF-e e NFC-e usam `NFE_COMPANY_ID`. NFS-e precisa de outra empresa, porque esse id pode existir só na API de NF-e; na conta de teste, ele dá 404 na API de NFS-e. Por precaução, a sonda usa a primeira empresa da conta em `Development` e pula a rota de NFS-e quando não acha nenhuma.
  - Uma divergência entre as duas respostas bloqueia o release.
- **Bloco B** (`SMOKE_WRITE=1`): o check "idempotency-key reusado -> mesma NF-e" sai. Ele falharia por desenho e gravaria uma segunda NF-e de teste. O `create` com chave fica, mas o release não depende mais do bloco B.

*Alternativa rejeitada*: provar o header com uma emissão de teste, como na primeira versão desta change. Grava um documento a cada release, pede autorização e, para NFS-e, depende de a conta de teste poder emitir.

## Risks / Trade-offs

- [Quem dependia do retry automático de `POST` com chave perde resiliência em falha transitória] → O erro chega com a fase. `:not_established` continua sendo repetido sozinho. A doc mostra o padrão de D7.
- [Um handshake TCP+TLS a mais por `POST`, de 1 a 3 RTT] → A emissão é assíncrona (202) e rara perto das leituras, e o polling por `GET` continua no pool. O `tax_calculation.calculate` paga o mesmo custo; o alívio fica para a change de D3 (alternativa adiada).
- [Sockets em `TIME_WAIT` no cliente com volume alto de `POST`] → O `Connection: close` faz o servidor fechar primeiro, e o `TIME_WAIT` fica do lado dele.
- [A borda da API pode passar a recusar o header] → Em 2026-12-09, a borda aceitou o header nas três rotas de emissão (D8). A sonda roda no bloco A do smoke, sem escrita, e uma divergência bloqueia o release.
- [Uma fase pode ser classificada errado numa falha rara] → O erro só pode cair para `:maybe_sent`, que é o lado seguro. Um engano reduz retentativas, nunca cria um reenvio inseguro.
- [Uma chave com caractere de controle passa a falhar] → Só quebra entrada que, enviada, já faria o `net/http` levantar `ArgumentError` (CR e LF) ou que nenhum servidor espera (NUL, TAB). O CHANGELOG registra a mudança em "Alterado".
- [O retry interno do `Net::HTTP` em `PUT`/`DELETE` continua] → Fica fora de escopo (Non-Goals), registrado para a change de regra por operação.

## Migration Plan

1. Lançar como 1.2.0, sozinha, antes de `fix-certificate-status-contract` e `fix-file-resource-downloads`.
2. Quem não passa chave: os `GET` não mudam. Todo `POST` sai do pool e passa a ser repetido quando a conexão não abriu.
3. Quem passa chave: a assinatura é a mesma. Esse chamador passa a tratar o erro com `phase` (D7).
4. Rollback: voltar para 1.1.0. Não há estado persistido.

## Open Questions

Nenhuma. As duas perguntas desta change foram respondidas em 2026-12-09:

- Onde a API gera o 429? A origem foi conferida na infraestrutura da API, e a resposta não muda esta change: o `POST` continua sem retentativa em 429 (D1). Os detalhes de infraestrutura ficam fora deste repositório, que é público.
- A borda aceita o header `Idempotency-Key` também em NFS-e? Sim, nas três rotas de emissão (D8).
