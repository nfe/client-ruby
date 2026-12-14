## 1. Paginação de empresas

- [x] 1.1 Criar `Nfe::Resources::Companies::PAGE_SIZE = 50` e usá-la como padrão de `page_count` em `list` e como tamanho de página e critério de parada em `list_each`. Declarar a constante em `sig/nfe/resources/companies.rbs`. Verificar: `bundle exec steep check` e `bundle exec rbs validate` sem erro.
- [x] 1.2 Atualizar o YARD de `list` (faixa aceita de 2 a 50, HTTP 400 fora dela, sem validação no cliente) e de `list_all` (páginas de 50). Verificar: nenhum tamanho de página 100 sobra em `lib/nfe/resources/companies.rb`.
- [x] 1.3 Testes em `spec/nfe/resources/companies_spec.rb`: `list` sem argumentos envia `pageCount=50`; `list_all` com 120 empresas faz 3 pedidos com `pageCount=50` e devolve as 120; os 4 helpers não enviam `pageCount` acima de 50; `list(page_count: 51)` envia 51 e o 400 traz a mensagem da API. Verificar: os exemplos novos passam, e o teste com páginas de 100 deixa de existir.

## 2. Mensagem de erro com corpo string JSON

- [x] 2.1 Em `Nfe::ErrorFactory`, usar como mensagem o corpo que é uma string JSON, com a mesma sanitização da mensagem lida de um objeto. Verificar: `bundle exec steep check` sem erro.
- [x] 2.2 Testes em `spec/nfe/error_factory_spec.rb`: o corpo `"pageCount must be between 1 and 50"` vira a mensagem; uma string longa é cortada; caracteres de controle saem; uma string vazia usa a mensagem padrão. Verificar: os exemplos novos passam.

## 3. Docs e samples

- [x] 3.1 Trocar 100 por 50 em `docs/recursos/companies.md`, `MIGRATION.md` e `skills/nfeio-ruby-sdk/references/data-services-and-lookups.md`. Verificar: a busca por `page_count: 100` não acha nada fora de `openspec/`.
- [x] 3.2 `samples/smoke_readonly.rb`: chamar `companies.list` sem argumentos e `companies.list_each`. Verificar: o smoke de leitura passa nessas duas checagens contra a API real.
- [x] 3.3 `samples/smoke_write.rb`: trocar a paginação manual de `first_development_company` por `companies.list_each`. Verificar: o bloco A (sem escrita) acha a empresa em Development contra a API real.

## 4. Verificação

- [x] 4.1 Sonda ao vivo só de leitura: `list` sem argumentos devolve 50 empresas; `list_each` devolve as mesmas empresas que a paginação manual com outro tamanho de página (20); `list(page_count: 51)` levanta `Nfe::InvalidRequestError` com a mensagem `pageCount must be between 1 and 50`. Verificar: a saída da sonda.
- [x] 4.2 Gate completo (`bundle exec rake`) no Ruby 3.2, 3.3 e 3.4, com as ferramentas de dev na versão que o CI resolve. Verificar: exit 0 nos três.

## 5. Release

- [x] 5.1 CHANGELOG `[1.2.1]` e `Nfe::VERSION = "1.2.1"`. Verificar: a seção cita a #21 e o gate continua verde.
