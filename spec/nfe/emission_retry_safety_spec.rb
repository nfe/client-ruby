# frozen_string_literal: true

require "json"

# Acceptance scenarios of nfe/client-ruby#20, at the resource level, through a
# real RetryingTransport (no sleeping) over an in-memory transport: the SDK
# never re-sends an emission POST that may have reached the API, with or
# without an idempotency key, and still retries what is safe to retry.
RSpec.describe "Emission retry safety (nfe/client-ruby#20)" do # rubocop:disable RSpec/DescribeClass
  let(:client) { Nfe::Client.new(api_key: "key") }
  let(:fake) { FakeTransport.new }

  before do
    retrying = Nfe::Http::RetryingTransport.new(inner: fake, sleep_fn: ->(_) {})
    allow(client).to receive(:build_transport).and_return(retrying)
  end

  def response(status, headers: {}, body: nil)
    Nfe::Http::Response.new(status: status, headers: headers, body: body)
  end

  it "sends an NFC-e once and raises the :maybe_sent timeout" do
    fake.enqueue(Nfe::TimeoutError.new("read timeout", phase: :maybe_sent)).enqueue(response(202))

    expect { client.consumer_invoices.create(company_id: "co_1", data: {}, idempotency_key: "sale-42") }
      .to raise_error(Nfe::TimeoutError) { |error| expect(error.phase).to eq(:maybe_sent) }
    expect(fake.call_count).to eq(1)
    expect(fake.requests.last.headers["Idempotency-Key"]).to eq("sale-42")
  end

  it "sends an NF-e once and raises ServerError on 503" do
    fake.enqueue(response(503, body: "{}")).enqueue(response(201, body: { "id" => "pi_1" }.to_json))

    expect { client.product_invoices.create(company_id: "co_1", data: {}, idempotency_key: "sale-42") }
      .to raise_error(Nfe::ServerError)
    expect(fake.call_count).to eq(1)
  end

  it "still retries a retrieve (GET) on 503 and returns the invoice" do
    fake.enqueue(response(503, body: "{}")).enqueue(response(200, body: { "id" => "pi_1" }.to_json))

    invoice = client.product_invoices.retrieve(company_id: "co_1", invoice_id: "pi_1")

    expect(invoice.id).to eq("pi_1")
    expect(fake.call_count).to eq(2)
  end

  it "re-sends an NFS-e whose connection never opened and returns the Pending" do
    location = "/v1/companies/co_1/serviceinvoices/inv-9"
    fake.enqueue(Nfe::ApiConnectionError.new("refused", phase: :not_established))
        .enqueue(response(202, headers: { "location" => location }))

    result = client.service_invoices.create(company_id: "co_1", data: {})

    expect(result).to be_a(Nfe::Resources::ServiceInvoicePending)
    expect(result.invoice_id).to eq("inv-9")
    expect(fake.call_count).to eq(2)
  end
end
