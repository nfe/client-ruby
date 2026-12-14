# Erros, retries, idempotência, multi-tenant e webhooks

## Hierarquia de erros

Toda exceção do SDK deriva de `Nfe::Error`. Um `rescue Nfe::Error` pega tudo.

```
Nfe::Error
├─ Nfe::AuthenticationError        # 401
├─ Nfe::AuthorizationError         # 403
├─ Nfe::InvalidRequestError        # 400/422 (+ validações client-side)
├─ Nfe::NotFoundError              # 404
├─ Nfe::ConflictError              # 409
├─ Nfe::RateLimitError             # 429   (#retry_after)
├─ Nfe::ServerError                # 5xx
├─ Nfe::ApiConnectionError         # falha de rede
│  └─ Nfe::TimeoutError            # timeout (subclasse!)
├─ Nfe::SignatureVerificationError # webhook
├─ Nfe::ConfigurationError         # mal-configurado (antes do HTTP)
└─ Nfe::InvoiceProcessingError     # 202 sem Location utilizável
```

> NÃO existem `ConnectionError`, `ValidationError`, `PollingTimeoutError`.
> `TimeoutError < ApiConnectionError`, então `rescue Nfe::ApiConnectionError`
> também captura timeouts.

Cada erro de resposta carrega: `#status_code`, `#request_id`, `#error_code`,
`#response_body`, `#response_headers`. Use `#to_h` para logar com segurança —
ele **omite** body e headers (que podem ter chave de API / senha / PII).

```ruby
begin
  client.product_invoices.create(company_id: id, data: payload)
rescue Nfe::AuthenticationError, Nfe::AuthorizationError => e
  logger.error(e.to_h); raise           # chave errada/sem permissão — não re-tentar
rescue Nfe::InvalidRequestError => e
  logger.warn(e.to_h)                   # payload inválido — corrija, não re-tente
rescue Nfe::ApiConnectionError => e
  handle_network_error(e, payload)      # decide pela fase — ver "Emissão segura"
rescue Nfe::Error => e
  report(e.to_h); raise                 # inclui 429/5xx: a nota pode existir
end
```

## Retries

O SDK já re-tenta no transporte (`max_retries`, padrão 3, com backoff +
jitter), mas só o que é seguro repetir:

| Método | 429 | 5xx | `:not_established` | `:maybe_sent` |
|---|---|---|---|---|
| `GET`, `HEAD`, `PUT`, `DELETE` | repete | repete | repete | repete |
| `POST` (com ou sem `idempotency_key:`) | não | não | repete | não |

```ruby
Nfe::Client.new(api_key: key, max_retries: 5, timeout: 30)
```

## Emissão segura

`idempotency_key:` (nas emissões) vira o header `Idempotency-Key`, mas a API
**ignora** esse header hoje: ela não deduplica emissões. Reenviar uma emissão
depois de um timeout de leitura, 429 ou 5xx pode gerar uma segunda nota.

`Nfe::ApiConnectionError#phase` (herdado por `Nfe::TimeoutError`) diz se o
pedido pode ter chegado à API:

- `:not_established` — o pedido não saiu (DNS, conexão recusada, timeout de
  conexão, TLS). O SDK já repetiu dentro de `max_retries`. Reenviar é seguro.
- `:maybe_sent` — a nota pode existir (timeout de leitura, reset). Concilie
  antes de reenviar.

```ruby
def handle_network_error(error, payload)
  if error.phase == :not_established
    enqueue_resend(payload)   # o pedido não saiu: reenviar é seguro
  else
    reconcile(payload)        # a nota pode existir: confira antes de reenviar
  end
end
```

Para que um reenvio indevido não vire outra nota:

- NF-e e NFC-e: série e número no payload. A API (ou a SEFAZ, cStat 539) recusa
  o reenvio da mesma venda.
- NFS-e: `externalId` no payload. A API não emite duas NFS-e com o mesmo
  `externalId`. Se a primeira nota já foi gravada, o reenvio falha com HTTP 400.
  Se ela ainda está na fila, a API aceita o reenvio (202, outro `invoice_id`), e
  essa nota termina em `IssueFailed`, com uma `flow_message` que diz que o
  `externalId` já existe.

  Uma nota com `status` `Error` não conta nessa regra. Depois dela, a API aceita
  o mesmo `externalId` de novo, e a nova nota pode ser emitida. Por isso, uma
  busca pelo `externalId` pode achar mais de uma nota. As notas em `Error` não
  foram emitidas.

> **Nunca** gere `retry` de uma emissão depois de `Nfe::RateLimitError`,
> `Nfe::ServerError` ou `:maybe_sent` sem conciliar antes.

## Multi-tenant (`request_options`)

`Nfe::RequestOptions` faz override **por chamada** sem mutar (nem reconstruir) o
`Client`. Campos nil caem na resolução normal por família.

```ruby
opts = Nfe::RequestOptions.new(api_key: tenant_api_key)  # ou base_url:, timeout:
client.service_invoices.create(company_id: id, data: payload, request_options: opts)
```

Útil para um único `Client` compartilhado (thread-safe) atendendo vários tenants
com chaves distintas.

## TLS

`ca_file`/`ca_path` (em `Nfe::Configuration`) só **adicionam** uma CA ao trust
store. Não há API para desabilitar verificação de peer (sem `VERIFY_NONE`, sem
`insecure_ssl`). O `insecureSsl` da API é propriedade do *alvo de entrega de
webhook* no servidor, não do TLS de saída do SDK.

## Webhooks — verificação e handler idempotente

```ruby
require "nfe"

def handle_webhook(request)   # ex.: Rack/Rails
  raw    = request.body.read                          # bytes BRUTOS (antes de parsear)
  sig    = request.get_header("HTTP_X_HUB_SIGNATURE") # header X-Hub-Signature
  secret = ENV.fetch("NFE_WEBHOOK_SECRET")

  unless Nfe::Webhook.verify_signature(payload: raw, signature: sig, secret: secret)
    return [401, {}, ["assinatura inválida"]]
  end

  event = Nfe::Webhook.construct_event(payload: raw, signature: sig, secret: secret)
  # event => Nfe::WebhookEvent(type:, data:, id:, created_at:)

  return [200, {}, ["duplicado"]] if already_processed?(event.id)  # DEDUPE obrigatório
  process!(event)
  mark_processed(event.id)
  [200, {}, ["ok"]]
end
```

Pontos-chave:

- **HMAC-SHA1** sobre os **bytes brutos**; header `X-Hub-Signature` (`sha1=`),
  comparação timing-safe e case-insensitive.
- `verify_signature` **nunca levanta** (retorna `false` p/ entrada inválida,
  algoritmo errado `sha256=`, tamanho/hex errado, secret vazio).
  `construct_event` levanta `Nfe::SignatureVerificationError` se assinatura/JSON
  falhar.
- Nunca re-serialize o objeto (`payload.to_json`) — bytes diferem dos assinados.
- **Validade ≠ frescor:** não há timestamp/nonce anti-replay. Assinatura válida
  prova autenticidade, **não** frescor → handler DEVE ser **idempotente** e
  **deduplicar** por `event.id` (ou id da nota).
- Tipos de evento **ao vivo** (`client.webhooks.fetch_event_types`): padrão
  `service_invoice.*`/`product_invoice.*`/`consumer_invoice.*` (46 ids). Os
  literais `invoice.*` do deprecated `get_available_events` **não existem** na API.
- Gerenciamento é **account-scoped** (`/v2/webhooks`, envelope `webHook`
  automático): `create_account_webhook` (a NFE.io pinga a `uri` e exige 2xx;
  `secret` 32–64 chars, ecoado só no create), `update_account_webhook` (**PUT
  integral** — sem `status` o hook é desativado; parta do retrieve),
  `delete_all_account_webhooks` (destrutivo, apaga TODOS). Os métodos
  company-scoped (`list`/`create`/... com `company_id`) estão deprecated —
  rota `/v1/companies/{id}/webhooks` retorna 404.
- Esquema legado `X-NFe-Signature`/SHA-256/Base64 **não** é suportado.

## Concorrência

Um `Nfe::Client` é seguro para compartilhar entre threads (Puma/Sidekiq): os
acessores de recurso e transportes são memoizados sob `Mutex`. Crie um por
processo e reutilize.
