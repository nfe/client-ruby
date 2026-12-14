# frozen_string_literal: true

# Smoke test de ESCRITA contra a API real (sandbox).
#
# Dois blocos:
#
#   A) Caminhos de erro — NÃO gravam nada. Rodam sempre.
#      - Validam, contra respostas reais, o mapeamento de exceções do SDK:
#        401 -> AuthenticationError, 404 -> NotFoundError,
#        422 -> InvalidRequestError.
#      - Sonda do header Idempotency-Key: envia a cada rota de emissão (NF-e,
#        NFC-e e NFS-e) um POST com JSON malformado, sem e com a chave. A API
#        recusa o corpo antes de executar a rota (400), então nada é gravado.
#        O mesmo 400 nos dois casos mostra que a borda da API deixa o header
#        passar. A API ignora o header hoje: ela não deduplica emissões.
#
#   B) Emissão de NF-e com Idempotency-Key — GRAVA um documento de teste
#      (environmentType: "Test"). Só roda com a trava SMOKE_WRITE=1, para
#      evitar emissão acidental.
#
# Pré-requisitos (samples/.env):
#   NFE_API_KEY       — chave principal
#   NFE_DATA_API_KEY  — chave de dados (opcional)
#   NFE_COMPANY_ID    — empresa de teste habilitada para NF-e (host api.nfse.io)
#
# A sonda de NFS-e usa a primeira empresa da conta em "Development" no host
# api.nfe.io, porque NFE_COMPANY_ID pode existir só na API de NF-e.
#
# Uso:
#   ruby samples/smoke_write.rb              # só os caminhos de erro
#   SMOKE_WRITE=1 ruby samples/smoke_write.rb  # + emissão de NF-e de teste
#
# Payload da NF-e: usa um exemplo embutido (mesmo de product_invoice_issue.rb).
# Para usar o seu, aponte NFE_NFE_PAYLOAD para um arquivo .json em camelCase.

require_relative "config"
require "json"
require "securerandom"

PASS = []
FAIL = []

# Executa o bloco e considera OK se NÃO levantar erro.
def check(label)
  result = yield
  puts "  \e[32m✓\e[0m #{label}"
  puts "      #{result}" if result && !result.to_s.empty?
  PASS << label
rescue StandardError => e
  puts "  \e[31m✗\e[0m #{label}"
  puts "      #{e.class}: #{e.message.to_s[0, 200]}"
  FAIL << label
end

# Considera OK quando o bloco levanta EXATAMENTE a exceção esperada (ou uma
# subclasse). Qualquer outra exceção — ou nenhuma — é falha.
def expect_error(label, klass)
  yield
  puts "  \e[31m✗\e[0m #{label}"
  puts "      não levantou erro algum (esperava #{klass})"
  FAIL << label
rescue klass => e
  detail = e.message.to_s.gsub(/\s+/, " ")[0, 160]
  puts "  \e[32m✓\e[0m #{label}"
  puts "      #{e.class}#{" — #{detail}" unless detail.empty?}"
  PASS << label
rescue StandardError => e
  puts "  \e[31m✗\e[0m #{label}"
  puts "      esperava #{klass}, veio #{e.class}: #{e.message.to_s[0, 160]}"
  FAIL << label
end

def section(title)
  puts
  puts "\e[1m#{title}\e[0m"
end

NFE_PAYLOAD = {
  id: SecureRandom.uuid,
  operationNature: "Venda de mercadoria",
  environmentType: "Test",
  buyer: {
    type: "LegalEntity",
    name: "Cliente Exemplo LTDA",
    federalTaxNumber: "11222333000181",
    email: "compras@cliente-exemplo.com.br",
    address: {
      country: "BRA", postalCode: "01310-100", street: "Avenida Paulista",
      number: "1000", district: "Bela Vista",
      city: { code: "3550308", name: "São Paulo" }, state: "SP"
    }
  },
  items: [
    {
      code: "001", description: "Produto de exemplo", ncm: "84713012",
      cfop: "5102", unit: "UN", quantity: 1.0, unitAmount: 100.0, totalAmount: 100.0
    }
  ]
}.freeze

def load_nfe_payload
  path = ENV["NFE_NFE_PAYLOAD"].to_s.strip
  return NFE_PAYLOAD if path.empty?

  JSON.parse(File.read(path), symbolize_names: true)
end

# POST com JSON malformado ("{"). Usa Client#request (@api private) porque
# nenhum recurso envia um corpo malformado. Devolve [status_code, title] do 400.
def malformed_post(family, path, idempotency_key: nil)
  $nfe.request(:post, family: family, path: path, body: "{",
                      headers: { "Content-Type" => "application/json" },
                      idempotency_key: idempotency_key)
  raise "esperava HTTP 400, mas a API aceitou o corpo malformado"
rescue Nfe::InvalidRequestError => e
  title = begin
    JSON.parse(e.response_body.to_s)["title"]
  rescue JSON::ParserError
    nil
  end
  [e.status_code, title]
end

# Compara status e title das duas respostas, não só a classe do erro: um 400
# gerado pela borda também viraria Nfe::InvalidRequestError.
def header_probe(label, family, path)
  check("#{label}  Idempotency-Key passa pela borda (sem escrita)") do
    without_key = malformed_post(family, path)
    with_key = malformed_post(family, path, idempotency_key: "smoke-#{SecureRandom.uuid}")
    raise "a resposta não veio do serviço (sem ProblemDetails): #{without_key.inspect}" if without_key[1].nil?
    raise "respostas divergem: sem chave #{without_key.inspect}, com #{with_key.inspect}" if without_key != with_key

    "mesmo #{without_key[0]} nos dois casos (title=#{without_key[1].inspect})"
  end
end

# Páginas de 50: a API recusa pageCount acima de 50 com HTTP 400, e o
# companies.list_each do SDK usa 100.
def first_development_company
  page_index = 0
  loop do
    page = $nfe.companies.list(page_index: page_index, page_count: 50)
    found = page.data.find { |c| c.environment == "Development" }
    return found.id if found
    return nil if page.data.size < 50

    page_index += 1
  end
end

puts "Smoke test de ESCRITA — sandbox — nfe-io #{Nfe::VERSION}"

company = $company_id.to_s.strip
abort "\nDefina NFE_COMPANY_ID no samples/.env para rodar este smoke." if company.empty?

# ---------------------------------------------------------------------------
# Bloco A — caminhos de erro (não gravam nada)
# ---------------------------------------------------------------------------
section "A) Caminhos de erro (sem escrita)"

expect_error("401  chave inválida -> AuthenticationError", Nfe::AuthenticationError) do
  bad = Nfe::Client.new(api_key: "chave-invalida-#{SecureRandom.hex(4)}",
                        data_api_key: "chave-invalida-#{SecureRandom.hex(4)}")
  bad.product_invoices.list(company_id: company, environment: "Test")
end

expect_error("404  invoice inexistente -> NotFoundError", Nfe::NotFoundError) do
  $nfe.product_invoices.retrieve(company_id: company, invoice_id: "0" * 24)
end

expect_error("422  payload inválido -> InvalidRequestError", Nfe::InvalidRequestError) do
  $nfe.product_invoices.create(company_id: company, data: { environmentType: "Test" })
end

header_probe("NF-e ", :cte, "/v2/companies/#{company}/productinvoices")
header_probe("NFC-e", :cte, "/v2/companies/#{company}/consumerinvoices")

nfse_company = begin
  first_development_company
rescue Nfe::Error => e
  puts "  \e[31m✗\e[0m NFS-e  falha ao listar empresas: #{e.class}"
  FAIL << "NFS-e  listar empresas"
  nil
end
if nfse_company
  header_probe("NFS-e", :main, "/v1/companies/#{nfse_company}/serviceinvoices")
else
  puts "  \e[33m–\e[0m NFS-e  pulado: nenhuma empresa em Development na conta."
end

# ---------------------------------------------------------------------------
# Bloco B — emissão de NF-e com Idempotency-Key (GRAVA doc de teste).
# A API ignora o header hoje; o create com chave só prova que a emissão com o
# header é aceita.
# ---------------------------------------------------------------------------
section "B) Emissão de NF-e de teste (grava documento)"

unless ENV["SMOKE_WRITE"] == "1"
  puts "  \e[33m–\e[0m pulado: defina SMOKE_WRITE=1 para emitir (grava NF-e de teste)."
  puts
  puts "Resumo: #{PASS.size} OK, #{FAIL.size} falha(s)"
  exit(FAIL.empty? ? 0 : 1)
end

issued_invoice_id = nil
idempotency_key = "smoke-#{SecureRandom.uuid}"

check("create  NF-e (environmentType: Test) -> Pending/Issued") do
  result = $nfe.product_invoices.create(
    company_id: company, data: load_nfe_payload, idempotency_key: idempotency_key
  )
  if result.issued?
    issued_invoice_id = result.resource.id
    "Issued imediato: #{result.resource.id} (status #{result.resource.flow_status})"
  else
    issued_invoice_id = result.invoice_id
    "Pending (202): invoice_id=#{result.invoice_id}  location=#{result.location}"
  end
end

if issued_invoice_id
  check("retrieve + poll até estado terminal (máx ~60s)") do
    final = nil
    20.times do
      inv = $nfe.product_invoices.retrieve(company_id: company, invoice_id: issued_invoice_id)
      final = inv.flow_status
      break if Nfe::FlowStatus.terminal?(final)

      sleep 3
    end
    "flow_status final=#{final.inspect}#{" (terminal)" if Nfe::FlowStatus.terminal?(final)}"
  end

  check("download_pdf -> NfeFileResource (URI, não bytes)") do
    res = $nfe.product_invoices.download_pdf(company_id: company, invoice_id: issued_invoice_id)
    "uri=#{res.respond_to?(:uri) ? res.uri.inspect : res.inspect[0, 120]}"
  end
end

puts
puts "Resumo: #{PASS.size} OK, #{FAIL.size} falha(s)"
exit(FAIL.empty? ? 0 : 1)
