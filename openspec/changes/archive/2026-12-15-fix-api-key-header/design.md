## Context

Ver `proposal.md` (Why). O estado atual que molda a abordagem:

- A chave entra numa linha só: `Client#default_headers` grava `"X-NFE-APIKEY" => api_key`. O `build_request` junta `default_headers`, os `headers:` do chamador e o `Idempotency-Key`, nessa ordem, com `Hash#merge`. O `Hash#merge` diferencia maiúsculas de minúsculas.
- O `Nfe::Http::NetHttp` grava cada entrada com `Net::HTTPHeader#[]=`, que não diferencia. Entre duas grafias do mesmo nome, vale a última. Um valor nil apaga o cabeçalho.
- O transporte não segue redirect, e todo 3xx levanta `Nfe::InvalidRequestError`. A chave nunca sai do host da API.
- O `Nfe::Http::Redactor` já redige o `authorization` e o `x-nfe-apikey`.
- Nenhuma opção pública (`Client`, `Configuration` e `RequestOptions`) aceita cabeçalhos extras. Só o `Client#request(headers:)` aceita, e ele está marcado como `@api private`.

## Goals / Non-Goals

**Goals:**

- Cada pedido leva uma credencial só, no `Authorization`.
- O `Request#headers` mostra o mesmo valor do fio, para o log e para o transporte falso dos testes.
- O resultado não muda para quem passa `X-NFE-APIKEY` em `headers:` sem um `Authorization` nil no mesmo pedido (D4).

**Non-Goals:**

- Mesclar os outros cabeçalhos (`Accept`, `Content-Type` e outros) sem diferenciar maiúsculas. Eles ficam como hoje.
- Mudar o transporte, que continua agnóstico à autenticação.

## Decisions

### D1. `Authorization: <chave>`, sem prefixo

A página de autenticação mostra essa forma. A série 0.x também usava essa forma.

Alternativas descartadas:

- `Bearer <chave>`: as specs usam Bearer para o token JWT, que é outra credencial.
- `Basic`: nenhuma página documenta essa forma para a chave.
- Os dois cabeçalhos: o SDK manteria o cabeçalho não documentado, sem ganho. Nos 3 hosts medidos (`api.nfe.io`, `api.nfse.io` e `address.api.nfe.io`), a API seguiu o `Authorization` quando recebeu os dois.

### D2. A regra fica no `Client`, não no transporte

O requisito "API key authentication header" pede um transporte agnóstico à autenticação. O `build_request` já resolve a chave e monta os cabeçalhos, então a regra entra ali, num método privado. O transporte, inclusive o falso dos testes, recebe o pedido pronto.

### D3. Os cabeçalhos de credencial viram uma entrada só

- Contam como credencial os nomes `authorization` e `x-nfe-apikey`, comparados em minúsculas sobre `name.to_s`. Assim, a regra vale para String e para Symbol.
- O valor vem do `Authorization` de `headers:`. Sem ele, vem do `X-NFE-APIKEY` de `headers:`. Sem os dois, vem da chave resolvida.
- Entre duas entradas com o mesmo nome em grafias diferentes, vale a última na ordem do Hash, como no `Net::HTTP`.
- As outras entradas de `headers:` passam como hoje.

Alternativas descartadas:

- Recusar o `X-NFE-APIKEY` em `headers:` com erro. Quebraria quem usa esse caminho hoje e pediria release minor.
- Mesclar todos os cabeçalhos sem diferenciar maiúsculas. Muda um comportamento que a issue não pede. Para os outros nomes, o `Net::HTTP` já envia o valor do chamador.

### D4. Conta a presença, não o valor

Uma entrada de credencial conta quando está em `headers:`, mesmo com valor nil ou vazio. Com nil, o pedido sai sem credencial, porque o `Net::HTTP` apaga um cabeçalho nil. A regra não cai para a chave resolvida. Assim, uma chave de cliente final que chega nil por engano não vira, em silêncio, a chave da conta configurada no `Client`.

Para o `X-NFE-APIKEY`, esse é o comportamento de hoje. Para o `Authorization`, muda: até a 1.2.1, um `Authorization` nil não tirava a chave, que saía no `X-NFE-APIKEY`. A change aceita essa mudança, porque ela fecha o mesmo risco de troca de conta. O caso só aparece em `Client#request(headers:)`, que é `@api private`, e o CHANGELOG registra a mudança.

Alternativas descartadas:

- Tratar nil como ausente (`||`). Essa forma trocaria de conta sem aviso.
- Ignorar só o `Authorization` nil, para repetir a 1.2.1 em todo caso. A regra ficaria assimétrica e manteria a troca de conta silenciosa para o `Authorization`.

### D5. A chave da família continua obrigatória

O `build_request` resolve a chave antes da regra, como hoje. Um cliente só com `data_api_key` que chama a família `main` continua levantando `Nfe::ConfigurationError`, mesmo com uma credencial em `headers:`. Assim, a change não abre um caminho novo sem chave configurada.

### D6. Release patch, sem deprecação

Nenhum método, classe ou opção muda. Nas rotas medidas (20 rotas `GET` e o smoke de leitura), o resultado não muda. Nas outras rotas, a documentação declara o `Authorization`, e o smoke de escrita (bloco A) cobre os caminhos de erro dos `POST` de emissão antes da release. Quem passa `X-NFE-APIKEY` em `headers:` também não vê mudança, a não ser com um `Authorization` nil no mesmo pedido (D4). Pelo `CONTRIBUTING.md`, correção sai em patch. Um aviso de deprecação para o `X-NFE-APIKEY` em `headers:` pediria release minor, então fica fora.

### D7. Os registros históricos não mudam

O design arquivado de `add-http-transport` (decisão D6) e o `openspec/REVIEW-v1-changeset.md` registram a escolha antiga. Eles ficam como estão. O CHANGELOG e esta change registram a troca.

## Risks / Trade-offs

- [Um filtro de log, de proxy ou de cassete do VCR procura só o nome `X-NFE-APIKEY`] → a chave passa sem filtro no `Authorization`. Mitigação: o CHANGELOG avisa e manda filtrar o `Authorization`. O logger do SDK já redige os dois nomes.
- [Um teste com stub confere o nome do cabeçalho] → o teste falha depois do upgrade. Mitigação: o CHANGELOG mostra o cabeçalho antigo e o novo.
- [Um gateway próprio usa ou reescreve o `Authorization`] → o gateway pode recusar ou trocar a chave. Mitigação: o CHANGELOG cita esse caso.
- [Um chamador passa `Authorization` nil em `headers:`] → o pedido passa a sair sem credencial (D4). Mitigação: o CHANGELOG registra a mudança. O caso só existe no `Client#request`, que é `@api private`.
- [A API recusa o `Authorization` sem prefixo] → risco baixo: é a forma documentada, e a série 0.x a usou. A sonda de 15/12/2026 mediu o mesmo código nos dois cabeçalhos em 20 rotas.
- [Downloads da NFS-e] → continuam levantando `Nfe::InvalidRequestError` com o 302. A troca não muda isso, e a correção fica para outra change.

## Migration Plan

- Merge, tag `v1.2.2` e publicação pelo `release.yml`.
- Rollback: quem precisar fixa a 1.2.1 (`gem "nfe-io", "1.2.1"`), que envia o `X-NFE-APIKEY`.
