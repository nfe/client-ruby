# frozen_string_literal: true

RSpec.describe Nfe::Client do
  subject(:client) { described_class.new(api_key: "key") }

  # Inject a request-capturing fake transport in place of the real Net::HTTP
  # stack, so #request can be exercised without network.
  def with_fake_transport(target, response: Nfe::Http::Response.new(status: 200, body: "{}"))
    fake = FakeTransport.new([response])
    allow(target).to receive(:build_transport).and_return(fake)
    fake
  end

  describe "construction" do
    it "instantiates with an API key and exposes its configuration" do
      expect(client).to be_a(described_class)
      expect(client.configuration).to be_a(Nfe::Configuration)
      expect(client.configuration.api_key).to eq("key")
    end

    it "accepts an injected configuration and ignores convenience args" do
      configuration = Nfe::Configuration.new(api_key: "k", timeout: 120)
      built = described_class.new(configuration: configuration, timeout: 5)
      expect(built.configuration).to be(configuration)
      expect(built.configuration.timeout).to eq(120)
    end
  end

  describe "resource accessors" do
    it "declares nineteen resource accessors (17 canonical + 2 RTC addons)" do
      expect(described_class::RESOURCES.size).to eq(19)
    end

    it "returns the right resource class for each accessor" do
      described_class::RESOURCES.each do |name, klass|
        expect(client.public_send(name)).to be_a(klass)
      end
    end

    it "memoizes each accessor (same instance on repeat reads)" do
      first = client.companies
      expect(client.companies).to be(first)
    end
  end

  describe "two-key model" do
    it "serves a data-family resource with only a data_api_key" do
      data_client = described_class.new(data_api_key: "data")
      fake = with_fake_transport(data_client)

      data_client.request(:get, family: :addresses, path: "/addresses/01310100")

      expect(fake.requests.last.headers["Authorization"]).to eq("data")
    end

    it "raises ConfigurationError when a main-family request has no main key" do
      data_client = described_class.new(data_api_key: "data")
      with_fake_transport(data_client)

      expect { data_client.request(:get, family: :main, path: "/v1/companies") }
        .to raise_error(Nfe::ConfigurationError)
    end

    it "raises ConfigurationError for a main-family request with no main key, even with a credential header" do
      data_client = described_class.new(data_api_key: "data")
      fake = with_fake_transport(data_client)

      [{ "X-NFE-APIKEY" => "caller" }, { "Authorization" => "caller" }].each do |headers|
        expect { data_client.request(:get, family: :main, path: "/v1/companies", headers: headers) }
          .to raise_error(Nfe::ConfigurationError)
      end
      expect(fake.call_count).to eq(0)
    end
  end

  describe "#request" do
    it "applies host, key, User-Agent and Accept headers" do
      fake = with_fake_transport(client)
      client.request(:get, family: :main, path: "/v1/companies")

      sent = fake.requests.last
      expect(sent.base_url).to eq("https://api.nfe.io")
      expect(sent.path).to eq("/v1/companies")
      expect(sent.headers["Authorization"]).to eq("key")
      expect(sent.headers["Accept"]).to eq("application/json")
      expect(sent.headers["User-Agent"]).to include(Nfe::VERSION)
    end

    it "includes the configured user_agent_suffix in the User-Agent" do
      suffixed = described_class.new(api_key: "key", user_agent_suffix: "my-app/2.1")
      fake = with_fake_transport(suffixed)
      suffixed.request(:get, family: :main, path: "/v1/companies")

      ua = fake.requests.last.headers["User-Agent"]
      expect(ua).to include(Nfe::VERSION)
      expect(ua).to include("my-app/2.1")
    end

    it "raises a typed error on a non-2xx response" do
      with_fake_transport(client, response: Nfe::Http::Response.new(status: 404, body: "{}"))
      expect { client.request(:get, family: :main, path: "/v1/missing") }
        .to raise_error(Nfe::NotFoundError)
    end

    it "treats 202 as success and returns the response" do
      with_fake_transport(client, response: Nfe::Http::Response.new(status: 202))
      response = client.request(:post, family: :main, path: "/v1/companies/x/invoices")
      expect(response.status).to eq(202)
    end
  end

  describe "API key header" do
    # The credential entries of a sent request, whatever the name's type or casing.
    def credential_entries(headers)
      headers.select { |name, _| %w[authorization x-nfe-apikey].include?(name.to_s.downcase) }
    end

    # The headers a fresh client sends for one request with the given caller headers.
    def sent_headers(headers, request_options: nil)
      fresh = described_class.new(api_key: "key")
      fake = with_fake_transport(fresh)
      fresh.request(:get, family: :main, path: "/v1/companies", headers: headers,
                          request_options: request_options)
      fake.requests.last.headers
    end

    it "sends the key of each of the six host families in Authorization, with no prefix" do
      keyed = described_class.new(api_key: "main-key", data_api_key: "data-key")
      fake = with_fake_transport(keyed)
      expected = {
        main: "main-key", cte: "main-key", addresses: "data-key",
        "legal-entity": "data-key", "natural-person": "data-key", "nfe-query": "data-key"
      }

      expected.each_key { |family| keyed.request(:get, family: family, path: "/ping") }

      expect(fake.requests.map(&:base_url).uniq.size).to eq(6)
      expect(fake.requests.map { |sent| sent.headers["Authorization"] }).to eq(expected.values)
      expect(fake.requests.map { |sent| credential_entries(sent.headers).keys }).to all(eq(["Authorization"]))
    end

    [nil, Nfe::RequestOptions.new(api_key: "tenant")].each do |options|
      context(options ? "with a per-call api_key" : "without request_options") do
        ["X-NFE-APIKEY", "x-nfe-apikey", "X-Nfe-Apikey", :"X-NFE-APIKEY", :"x-nfe-apikey"].each do |name|
          it "sends #{name.inspect} from headers: as the single Authorization entry" do
            sent = sent_headers({ name => "caller-key" }, request_options: options)

            expect(credential_entries(sent)).to eq("Authorization" => "caller-key")
          end
        end
      end
    end

    it "sends the caller's Authorization when headers: also carries X-NFE-APIKEY, in either order" do
      [{ "X-NFE-APIKEY" => "legacy", "Authorization" => "documented" },
       { "Authorization" => "documented", "X-NFE-APIKEY" => "legacy" },
       { authorization: "documented", "x-nfe-apikey": "legacy" }].each do |headers|
        expect(credential_entries(sent_headers(headers))).to eq("Authorization" => "documented")
      end
    end

    it "uses the last of two entries with the same credential name in different casing" do
      expect(credential_entries(sent_headers({ "x-nfe-apikey" => "first", "X-NFE-APIKEY" => "last" })))
        .to eq("Authorization" => "last")
      expect(credential_entries(sent_headers({ authorization: "first", "Authorization" => "last" })))
        .to eq("Authorization" => "last")
    end

    it "lets a present nil Authorization win over the caller's X-NFE-APIKEY" do
      sent = sent_headers({ "Authorization" => nil, "X-NFE-APIKEY" => "legacy" })

      expect(credential_entries(sent)).to eq("Authorization" => nil)
    end

    it "keeps an empty credential value instead of falling back to the resolved key" do
      expect(credential_entries(sent_headers({ "X-NFE-APIKEY" => "" }))).to eq("Authorization" => "")
    end

    it "lets a lowercase authorization in headers: replace the key" do
      sent = sent_headers({ "authorization" => "caller-key" })

      expect(credential_entries(sent)).to eq("Authorization" => "caller-key")
    end

    it "keeps a nil credential header instead of falling back to the resolved key" do
      options = Nfe::RequestOptions.new(api_key: "tenant")

      [{ "X-NFE-APIKEY" => nil }, { authorization: nil }].each do |headers|
        expect(credential_entries(sent_headers(headers))).to eq("Authorization" => nil)
        expect(credential_entries(sent_headers(headers, request_options: options))).to eq("Authorization" => nil)
      end
    end

    it "passes the other caller headers through unchanged" do
      sent = sent_headers({ "X-NFE-APIKEY" => "caller-key", "Content-Type" => "text/plain" })

      expect(sent).to include("Content-Type" => "text/plain", "Accept" => "application/json")
    end

    it "keeps the key out of every log line of a real RetryingTransport" do
      lines = []
      logger = double("DuckLogger")
      %i[info warn error].each { |level| allow(logger).to receive(level) { |line| lines << line } }
      fake = FakeTransport.new([Nfe::Http::Response.new(status: 503), Nfe::Http::Response.new(status: 500)])
      policy = Nfe::Http::RetryPolicy.new(max_retries: 1, base_delay: 0.0, max_delay: 0.0, jitter: 0.0)
      logged = described_class.new(api_key: "key-secret-123")
      allow(logged).to receive(:build_transport)
        .and_return(Nfe::Http::RetryingTransport.new(inner: fake, policy: policy, sleep_fn: ->(_) {}, logger: logger))

      expect { logged.request(:get, family: :main, path: "/v1/companies") }.to raise_error(Nfe::ServerError)

      expect(fake.requests.last.headers["Authorization"]).to eq("key-secret-123")
      expect(lines.size).to eq(3)
      expect(lines.first).to match(/"Authorization"\s*=>\s*"\[REDACTED\]"/)
      expect(lines.join("\n")).not_to include("key-secret-123")
    end
  end

  describe "Idempotency-Key header" do
    def post_with(key)
      client.request(:post, family: :main, path: "/v1/companies/c1/serviceinvoices",
                            body: "{}", idempotency_key: key)
    end

    it "sends the key as the Idempotency-Key header" do
      fake = with_fake_transport(client)
      post_with("order-42")

      sent = fake.requests.last
      expect(sent.headers["Idempotency-Key"]).to eq("order-42")
      expect(sent.idempotency_key).to eq("order-42")
    end

    it "sends no header for a nil or an empty key" do
      fake = with_fake_transport(client)
      post_with(nil)
      post_with("")

      expect(fake.requests.map(&:headers)).to all(satisfy { |headers| !headers.key?("Idempotency-Key") })
    end

    it "rejects a key with a control character before any HTTP request" do
      fake = with_fake_transport(client)

      ["a\r\nb", "a\u0000b", "a\tb"].each do |key|
        expect { post_with(key) }.to raise_error(Nfe::InvalidRequestError, /idempotency_key/)
      end
      expect(fake.call_count).to eq(0)
    end

    it "sends a long key without a length limit" do
      fake = with_fake_transport(client)
      post_with("k" * 300)

      expect(fake.requests.last.headers["Idempotency-Key"]).to eq("k" * 300)
    end

    it "sends a non-String key in its string form" do
      fake = with_fake_transport(client)
      post_with(42)

      expect(fake.requests.last.headers["Idempotency-Key"]).to eq("42")
    end

    it "wins over a caller header with the same name" do
      fake = with_fake_transport(client)
      client.request(:post, family: :main, path: "/v1/x", headers: { "Idempotency-Key" => "stale" },
                            idempotency_key: "fresh")

      expect(fake.requests.last.headers["Idempotency-Key"]).to eq("fresh")
    end

    it "is redacted in the start log line of a real RetryingTransport" do
      lines = []
      logger = double("DuckLogger", warn: nil, error: nil)
      allow(logger).to receive(:info) { |line| lines << line }
      fake = FakeTransport.new([Nfe::Http::Response.new(status: 202)])
      logged = described_class.new(api_key: "key")
      allow(logged).to receive(:build_transport)
        .and_return(Nfe::Http::RetryingTransport.new(inner: fake, sleep_fn: ->(_) {}, logger: logger))

      logged.request(:post, family: :main, path: "/v1/companies/c1/serviceinvoices",
                            body: "{}", idempotency_key: "idem-secret-123")

      expect(fake.requests.last.headers["Idempotency-Key"]).to eq("idem-secret-123")
      expect(lines.join).to match(/"Idempotency-Key"\s*=>\s*"\[REDACTED\]"/)
      expect(lines.join).not_to include("idem-secret-123")
    end
  end

  describe "thread safety" do
    it "returns one shared instance to concurrent first readers" do
      shared = described_class.new(api_key: "key")
      results = Queue.new

      threads = Array.new(16) do
        Thread.new { results << shared.companies }
      end
      threads.each(&:join)

      instances = []
      instances << results.pop until results.empty?
      expect(instances.uniq.size).to eq(1)
    end
  end
end
