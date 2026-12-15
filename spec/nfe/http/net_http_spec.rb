# frozen_string_literal: true

require "socket"
require "zlib"
require "stringio"

# Minimal canned HTTP/1.1 server backed by stdlib TCPServer (no webrick, no gems).
# Serves a single response per accepted connection, optionally delaying the write
# to exercise read timeouts, then records the raw request it received.
class CannedHttpServer
  attr_reader :port

  def initialize(response:, delay: 0)
    @response = response
    @delay = delay
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @requests = Queue.new
    @thread = Thread.new { serve_loop }
  end

  def last_request
    @requests.pop
  end

  def base_url
    "http://127.0.0.1:#{@port}"
  end

  def shutdown
    @thread.kill
    @server.close
  rescue IOError
    # already closed
  end

  private

  def serve_loop
    loop do
      client = @server.accept
      raw = read_request(client)
      @requests << raw
      sleep(@delay) if @delay.positive?
      client.write(@response)
      client.close
    rescue IOError, Errno::ECONNRESET
      next
    end
  end

  def read_request(client)
    request_line = client.gets.to_s
    headers = +""
    while (line = client.gets) && line != "\r\n"
      headers << line
    end
    request_line + headers
  end
end

# Minimal HTTP/1.1 server that keeps connections alive (it never answers
# "Connection: close"). It counts accepted connections, records each raw
# request, and reports when a client closes its end of a connection (EOF).
class KeepAliveHttpServer
  attr_reader :port

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @connections = Queue.new
    @requests = Queue.new
    @eofs = Queue.new
    @threads = []
    @acceptor = Thread.new { accept_loop }
  end

  def base_url
    "http://127.0.0.1:#{@port}"
  end

  def connection_count
    @connections.size
  end

  def requests
    Array.new(@requests.size) { @requests.pop }
  end

  # Waits up to +timeout+ seconds for each of +count+ client-side closes and
  # returns how many arrived.
  def wait_for_eofs(count, timeout: 2)
    Array.new(count) { @eofs.pop(timeout: timeout) }.compact.size
  end

  def shutdown
    @acceptor.kill
    @threads.each(&:kill)
    @server.close
  rescue IOError
    nil
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      @connections << socket
      @threads << Thread.new(socket) { |client| serve(client) }
    end
  rescue IOError
    nil
  end

  def serve(client)
    while (raw = read_request(client))
      @requests << raw
      client.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
    end
    @eofs << :eof
  rescue IOError, SystemCallError
    nil
  ensure
    client.close
  end

  def read_request(client)
    request_line = client.gets
    return nil if request_line.nil?

    headers = +""
    while (line = client.gets) && line != "\r\n"
      headers << line
    end
    length = headers[/^content-length:\s*(\d+)/i, 1].to_i
    client.read(length) if length.positive?
    request_line + headers
  end
end

RSpec.describe Nfe::Http::NetHttp do
  subject(:transport) { described_class.new }

  def gzip(string)
    io = StringIO.new
    gz = Zlib::GzipWriter.new(io)
    gz.write(string)
    gz.close
    io.string
  end

  def http_response(status_line:, headers: {}, body: "")
    head = ["HTTP/1.1 #{status_line}"]
    headers.each { |k, v| head << "#{k}: #{v}" }
    head << "Content-Length: #{body.bytesize}" unless headers.keys.map(&:downcase).include?("content-length")
    head << "Connection: close"
    "#{head.join("\r\n")}\r\n\r\n#{body}"
  end

  def request_for(server, method: "GET", path: "/v1/ping", body: nil, headers: {})
    Nfe::Http::Request.new(
      method: method, base_url: server.base_url, path: path, headers: headers, body: body
    )
  end

  it "performs a basic GET returning 200 and a JSON body" do
    server = CannedHttpServer.new(
      response: http_response(status_line: "200 OK", headers: { "Content-Type" => "application/json" },
                              body: '{"ok":true}')
    )
    response = transport.call(request_for(server))

    expect(response.status).to eq(200)
    expect(response.body).to eq('{"ok":true}')
    expect(response.header("content-type")).to eq("application/json")
  ensure
    server.shutdown
  end

  it "sends POST bodies and the configured headers to the wire" do
    server = CannedHttpServer.new(response: http_response(status_line: "201 Created"))
    transport.call(request_for(server, method: "POST", body: '{"a":1}',
                                       headers: { "Authorization" => "k123" }))

    raw = server.last_request
    expect(raw).to include("POST /v1/ping")
    expect(raw.downcase).to include("authorization: k123")
  ensure
    server.shutdown
  end

  describe "with Nfe::Client" do
    # The whole path: the Client builds the headers, and NetHttp writes them.
    def wire_lines(server, headers)
      client = Nfe::Client.new(api_key: "configured-key")
      client.request(:get, family: :main, path: "/v1/ping", headers: headers,
                           request_options: Nfe::RequestOptions.new(base_url: server.base_url))
      server.last_request.split("\r\n").map(&:downcase)
    end

    it "sends one Authorization line and no X-NFE-APIKEY line" do
      server = CannedHttpServer.new(response: http_response(status_line: "200 OK", body: "{}"))
      lines = wire_lines(server, { "x-nfe-apikey" => "caller-key" })

      expect(lines.grep(/\Aauthorization:/)).to eq(["authorization: caller-key"])
      expect(lines.grep(/\Ax-nfe-apikey:/)).to be_empty
    ensure
      server.shutdown
    end

    it "sends the configured key when the caller passes no credential header" do
      server = CannedHttpServer.new(response: http_response(status_line: "200 OK", body: "{}"))
      lines = wire_lines(server, {})

      expect(lines.grep(/\Aauthorization:/)).to eq(["authorization: configured-key"])
      expect(lines.grep(/\Ax-nfe-apikey:/)).to be_empty
    ensure
      server.shutdown
    end

    it "sends no credential line when the credential header is nil" do
      server = CannedHttpServer.new(response: http_response(status_line: "200 OK", body: "{}"))
      lines = wire_lines(server, { "X-NFE-APIKEY" => nil })

      expect(lines.grep(/\A(authorization|x-nfe-apikey):/)).to be_empty
    ensure
      server.shutdown
    end
  end

  it "sends only the request headers, never the idempotency_key member" do
    server = CannedHttpServer.new(response: http_response(status_line: "201 Created"))
    transport.call(Nfe::Http::Request.new(method: "POST", base_url: server.base_url, path: "/v1/x",
                                          body: "{}", idempotency_key: "member-only"))

    raw = server.last_request.downcase
    expect(raw).not_to include("idempotency-key")
    expect(raw).not_to include("member-only")
  ensure
    server.shutdown
  end

  it "lowercases response header names" do
    server = CannedHttpServer.new(
      response: http_response(status_line: "200 OK", headers: { "X-Request-Id" => "req_9" })
    )
    response = transport.call(request_for(server))

    expect(response.headers).to have_key("x-request-id")
    expect(response.header("X-Request-Id")).to eq("req_9")
  ensure
    server.shutdown
  end

  it "decompresses a gzip body and drops content-encoding/content-length" do
    body = gzip('{"big":"payload"}')
    server = CannedHttpServer.new(
      response: http_response(status_line: "200 OK",
                              headers: { "Content-Encoding" => "gzip" }, body: body)
    )
    response = transport.call(request_for(server))

    expect(response.body).to eq('{"big":"payload"}')
    expect(response.header("content-encoding")).to be_nil
    expect(response.header("content-length")).to be_nil
  ensure
    server.shutdown
  end

  it "defaults Accept-Encoding to gzip when the caller does not set it" do
    server = CannedHttpServer.new(response: http_response(status_line: "200 OK"))
    transport.call(request_for(server))

    expect(server.last_request.downcase).to include("accept-encoding: gzip")
  ensure
    server.shutdown
  end

  it "preserves a 202 and its Location header without following it" do
    server = CannedHttpServer.new(
      response: http_response(status_line: "202 Accepted",
                              headers: { "Location" => "/v1/companies/1/serviceinvoices/9" })
    )
    response = transport.call(request_for(server, method: "POST", body: "{}"))

    expect(response.status).to eq(202)
    expect(response.location).to eq("/v1/companies/1/serviceinvoices/9")
  ensure
    server.shutdown
  end

  it "raises Nfe::TimeoutError when the read times out" do
    server = CannedHttpServer.new(response: http_response(status_line: "200 OK"), delay: 1)
    request = Nfe::Http::Request.new(
      method: "GET", base_url: server.base_url, path: "/slow", read_timeout: 0.2
    )

    expect { transport.call(request) }
      .to raise_error(Nfe::TimeoutError) { |error| expect(error.phase).to eq(:maybe_sent) }
  ensure
    server.shutdown
  end

  it "raises Nfe::ApiConnectionError when the connection is refused" do
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.addr[1]
    closed.close
    request = Nfe::Http::Request.new(method: "GET", base_url: "http://127.0.0.1:#{port}", path: "/")

    expect { transport.call(request) }
      .to raise_error(Nfe::ApiConnectionError) { |error| expect(error.phase).to eq(:not_established) }
  end

  describe "failure phase of a POST" do
    def post_to(base_url, read_timeout: nil)
      Nfe::Http::Request.new(method: "POST", base_url: base_url, path: "/v1/companies/c1/serviceinvoices",
                             body: "{}", read_timeout: read_timeout)
    end

    # Makes the next Net::HTTP.new return a real, never-started connection whose
    # #start raises +error+ (a connect timeout, or a proxy refusing CONNECT).
    def stub_start_failure(error)
      http = Net::HTTP.new("127.0.0.1", 1)
      allow(http).to receive(:start).and_raise(error)
      allow(Net::HTTP).to receive(:new).and_return(http)
    end

    it "is :not_established when nothing listens on the port, keeping the cause" do
      closed = TCPServer.new("127.0.0.1", 0)
      port = closed.addr[1]
      closed.close

      expect { transport.call(post_to("http://127.0.0.1:#{port}")) }
        .to raise_error(Nfe::ApiConnectionError) { |error|
          expect(error).not_to be_a(Nfe::TimeoutError)
          expect(error.phase).to eq(:not_established)
          expect(error.cause).to be_a(SystemCallError)
        }
    end

    it "is :maybe_sent when the server reads the POST and does not answer in time" do
      server = CannedHttpServer.new(response: http_response(status_line: "201 Created"), delay: 1)

      expect { transport.call(post_to(server.base_url, read_timeout: 0.2)) }
        .to raise_error(Nfe::TimeoutError) { |error| expect(error.phase).to eq(:maybe_sent) }
      expect(server.last_request).to start_with("POST /v1/companies/c1/serviceinvoices")
    ensure
      server.shutdown
    end

    it "is :not_established on a connect timeout, as a TimeoutError" do
      stub_start_failure(Net::OpenTimeout.new("execution expired"))

      expect { transport.call(post_to("http://127.0.0.1:1")) }
        .to raise_error(Nfe::TimeoutError) { |error|
          expect(error.phase).to eq(:not_established)
          expect(error.cause).to be_a(Net::OpenTimeout)
        }
    end

    it "is :not_established when the proxy refuses the CONNECT tunnel" do
      stub_start_failure(Net::HTTPClientException.new('407 "Proxy Authentication Required"', nil))

      expect { transport.call(post_to("http://127.0.0.1:1")) }
        .to raise_error(Nfe::ApiConnectionError) { |error|
          expect(error.phase).to eq(:not_established)
          expect(error.cause).to be_a(Net::HTTPClientException)
        }
    end
  end

  describe "connection use by method" do
    let(:server) { KeepAliveHttpServer.new }

    after { server.shutdown }

    it "reuses one pooled connection for two GETs" do
      2.times { transport.call(request_for(server)) }

      expect(server.connection_count).to eq(1)
    end

    it "opens a connection of its own for each POST and closes it after the response" do
      transport.call(request_for(server))
      2.times { transport.call(request_for(server, method: "POST", body: "{}")) }

      expect(server.connection_count).to eq(3)
      posts = server.requests.select { |raw| raw.start_with?("POST") }
      expect(posts.size).to eq(2)
      expect(posts).to all(match(/^connection: close\r$/i))
      expect(server.wait_for_eofs(2)).to eq(2)
    end

    it "never returns a POST connection to the pool" do
      transport.call(request_for(server, method: "POST", body: "{}"))

      expect(transport.instance_variable_get(:@pool)).to be_empty
    end
  end

  it "reuses a single pooled connection for the same origin" do
    server = CannedHttpServer.new(response: http_response(status_line: "200 OK"))
    transport.call(request_for(server))
    pool = transport.instance_variable_get(:@pool)

    expect(pool.keys).to eq(["127.0.0.1:#{server.port}"])
    expect(pool.values.first.size).to eq(1)
  ensure
    server.shutdown
  end

  it "enforces TLS VERIFY_PEER for https origins without a real handshake" do
    uri = URI.parse("https://api.nfse.io/v2/ping")
    http = transport.send(:build_connection, uri)

    expect(http.use_ssl?).to be(true)
    expect(http.verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER)
  end

  it "applies an optional ca_file to the https connection" do
    transport = described_class.new(ca_file: "/etc/ssl/custom.pem")
    http = transport.send(:build_connection, URI.parse("https://api.nfse.io"))

    expect(http.ca_file).to eq("/etc/ssl/custom.pem")
  end
end
