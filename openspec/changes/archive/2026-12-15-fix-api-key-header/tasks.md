## 1. Cabeçalho da chave

- [x] 1.1 Em `Client#default_headers`, trocar `"X-NFE-APIKEY" => api_key` por `"Authorization" => api_key`. Verificar: em `lib/`, o `X-NFE-APIKEY` só aparece no `Nfe::Http::Redactor` e na regra dos cabeçalhos de credencial do `Client` (tarefa 1.2).
- [x] 1.2 No `build_request`, juntar os cabeçalhos de credencial de `headers:` numa entrada só, `"Authorization"` (design D3 e D4). Contam os nomes `authorization` e `x-nfe-apikey`, em qualquer grafia, como String ou Symbol. A prioridade é: `Authorization` de `headers:`, depois `X-NFE-APIKEY` de `headers:`, depois a chave resolvida. Uma entrada conta quando está presente, mesmo com valor nil. Declarar os métodos privados novos em `sig/nfe/client.rbs`. Verificar: `bundle exec steep check` e `bundle exec rbs validate` sem erro.
- [x] 1.3 Atualizar o YARD de `Client#request` com a regra dos cabeçalhos de credencial e recomendar `request_options:` para trocar a chave. Verificar: o YARD cita o `Authorization` e o `request_options:`.

## 2. Testes

- [x] 2.1 Trocar `X-NFE-APIKEY` por `Authorization` nos testes que conferem a chave enviada: 16 linhas em 9 arquivos. O `redactor_spec.rb` e o `errors_spec.rb` não mudam. Verificar: `git grep -n -i x-nfe-apikey spec/` só acha esses dois arquivos e os testes novos da regra e da ausência do cabeçalho.
- [x] 2.2 Em `spec/nfe/client_spec.rb`, testar as 6 famílias de host: cada pedido leva `Authorization` com a chave da família, sem prefixo (`api_key` em `main` e `cte`; `data_api_key` nas 4 famílias de dados), e nenhum pedido leva `X-NFE-APIKEY` em nenhuma grafia. Verificar: os exemplos novos passam.
- [x] 2.3 Testar a regra dos cabeçalhos de credencial: `X-NFE-APIKEY` em `headers:` como String e como Symbol, em maiúsculas e em minúsculas, com e sem `RequestOptions#api_key`; `Authorization` e `X-NFE-APIKEY` juntos; `authorization` em minúsculas; valor nil sem cair para a chave resolvida; `Request#headers` com uma entrada só de credencial. Verificar: os exemplos novos passam.
- [x] 2.4 Testar o fio com o `Net::HTTP` real, no servidor local de `spec/nfe/http/net_http_spec.rb`: um pedido do `Client` com `x-nfe-apikey` em minúsculas em `headers:` sai com uma linha `Authorization` só e nenhuma linha `X-NFE-APIKEY`; com valor nil, o pedido sai sem credencial. Verificar: os exemplos novos passam.
- [x] 2.5 Testar o log: com logger, a linha de início mostra `"Authorization" => "[REDACTED]"`, e a chave não aparece em nenhuma linha. Verificar: o exemplo novo passa.

## 3. Docs e CHANGELOG

- [x] 3.1 Em `docs/configuration.md`, documentar que a chave vai no `Authorization`, sem prefixo, e o que muda para stubs de teste, filtros de log e gateways próprios. Verificar: a página cita `Authorization: <chave>` e a versão em que o cabeçalho mudou.
- [x] 3.2 No CHANGELOG, em `[Não lançado]`, na seção `### Alterado`: o cabeçalho antigo e o novo, quem pode notar a troca, o que fazer e a regra dos cabeçalhos de credencial. Verificar: a seção cita a nfe/client-ruby#24.

## 4. Verificação

- [x] 4.1 Gate completo (`bundle exec rake`) no Ruby 3.2, 3.3 e 3.4, com as ferramentas de dev na versão que o CI resolve. Verificar: exit 0 nos três.
- [x] 4.2 Smoke de leitura contra a API real: `ruby -Ilib samples/smoke_readonly.rb` no `master` e neste branch. Verificar: cada verificação tem o mesmo resultado nas duas execuções, inclusive a classe do erro, e nenhuma termina em `Nfe::AuthenticationError` nem fica como pulada. O PR registra só essa conclusão.
- [x] 4.3 Caminhos de erro do smoke de escrita: `SMOKE_WRITE=0 ruby -Ilib samples/smoke_write.rb` neste branch (bloco A, sem gravação). Verificar: todas as verificações do bloco A passam, nenhuma fica como pulada, e o bloco B fica pulado. O PR registra só essa conclusão.

## 5. Release

- [x] 5.1 CHANGELOG `[1.2.2]` e `Nfe::VERSION = "1.2.2"`, com `spec/nfe/version_spec.rb`. Verificar: a seção cita a nfe/client-ruby#24, e o gate continua verde.
