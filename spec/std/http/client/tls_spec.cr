require "../spec_helper"
require "http/server"
require "http/client"
require "log/spec"
require "http/web_socket"
require "http/server/handlers/websocket_handler"
require "../../../support/ssl"
require "../../../support/http_tls"

private alias TLS = Crystal::Beryl::TLS
private alias ExtensionCodec = TLS::Messages::ExtensionCodec

# Capture the two directions below Beryl on this connection. Replay each
# through its own record layer so TCP splits and compatibility records do
# not determine where a hello starts.
private class RecordingSocket < IO
  getter from_client = IO::Memory.new
  getter from_server = IO::Memory.new

  def initialize(@socket : TCPSocket, @completed : Channel(RecordingSocket))
  end

  # Preserve the Int32 return required by callers of IO#read.
  def read(slice : Bytes) : Int32
    @socket.read(slice).tap { |count| @from_client.write(slice[0_u8, count]) }
  end

  def write(slice : Bytes) : Nil
    @from_server.write(slice)
    @socket.write(slice)
  end

  def close : Nil
    return if closed?
    @socket.close
    @completed.send(self)
  end

  delegate closed?, flush, local_address, remote_address, to: @socket
end

private class RecordingListener
  include Socket::Server

  getter completed = Channel(RecordingSocket).new(1_u8)

  def initialize(@listener : TCPServer)
  end

  def accept? : RecordingSocket?
    if socket = @listener.accept?
      RecordingSocket.new(socket, completed)
    end
  end

  def accept : RecordingSocket
    accept? || raise Socket::Error.new("Closed stream")
  end

  delegate close, local_address, to: @listener
end

private def read_client_hello(records : TLS::RecordLayer) : TLS::Messages::ClientHello
  type, body = TLS::Messages.unwrap(records.read_handshake_message)
  type.should eq TLS::HandshakeType::ClientHello
  TLS::Messages::ClientHello.decode(body)
end

private def list_of_share_groups(hello : TLS::Messages::ClientHello) : Array(UInt16)
  shares = hello.extension(TLS::ExtensionType::KeyShare) || fail "ClientHello omitted key_share"
  ExtensionCodec.decode_client_key_shares(shares).map(&.group_value)
end

# HTTP::Client's TLS on Beryl, the default: certificates are verified by
# default, and a server that stops at TLS 1.2 gets an error that names
# TLS 1.3. The server is OpenSSL's, as in server_spec.cr.
private def with_tls_server(server_context : OpenSSL::SSL::Context::Server, &)
  server = HTTP::Server.new do |context|
    context.response.print "ok"
  end
  address = server.bind_tls "127.0.0.1", 0, server_context
  spawn { server.listen }
  begin
    yield address
  ensure
    server.close
  end
end

# A Beryl TLS server that requires a client certificate issued by the test CA
# in spec/std/data/beryl_client_certificates. It answers each request with
# "ok" and sends the subject of the certificate the client presented on
# *peer_subjects*, or the error its handshake ended with on *server_errors*.
private def with_client_certificate_server(&)
  context = Crystal::Beryl::TLS::Context::Server.new
  context.certificate_chain = datapath("beryl_client_certificates", "server.pem")
  context.private_key = datapath("beryl_client_certificates", "server.key")
  context.client_verify_mode = Crystal::Beryl::TLS::ClientVerifyMode::Required
  context.client_ca_certificates = datapath("beryl_client_certificates", "ca.pem")

  tcp_server = TCPServer.new("127.0.0.1", 0)
  peer_subjects = Channel(String).new(1)
  server_errors = Channel(Exception).new(1)
  spawn do
    while tcp_socket = tcp_server.accept?
      begin
        tls_socket = Crystal::Beryl::TLS::Socket::Server.new(tcp_socket, context, sync_close: true)
        peer_certificate = tls_socket.peer_certificate
        peer_subjects.send(peer_certificate ? peer_certificate.subject.to_s : "")
        HTTP::Request.from_io(tls_socket)
        tls_socket << "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
        tls_socket.close
      rescue error
        tcp_socket.close
        server_errors.send(error)
      end
    end
  end

  begin
    yield tcp_server.local_address, peer_subjects, server_errors
  ensure
    tcp_server.close
  end
end

private def client_certificate_context(*, has_certificate : Bool) : HTTP::Client::TLSClientContext
  context = HTTP::Client::TLSClientContext.new
  context.ca_certificates = datapath("beryl_client_certificates", "ca.pem")
  if has_certificate
    context.certificate_chain = datapath("beryl_client_certificates", "client.pem")
    context.private_key = datapath("beryl_client_certificates", "client.key")
  end
  context
end

describe HTTP::Client do
  describe "TLS on Beryl" do
    it "negotiates secp384r1 on retry with a P-384-only server and warns at both ends" do
      server_context, client_context = http_server_tls_context_pair
      group = Crystal::Beryl::TLS::NamedGroup::Secp384r1
      server_context.list_of_groups.last.should eq group
      client_context.list_of_groups.last.should eq group
      client_context.list_of_key_share_groups.includes?(group).should be_false
      server_context.list_of_groups = [group]

      server = HTTP::Server.new { |context| context.response.print "ok" }
      listener = RecordingListener.new(TCPServer.new("127.0.0.1", 0_u8))
      server.bind TLS::Server.new(listener, server_context)
      address = listener.local_address
      run_server(server) do
        Log.capture("crystal.beryl.tls", :warn) do |logs|
          HTTP::Client.get("https://#{address}/", tls: client_context).body.should eq "ok"
          # The client and server fibers can finish in either order.
          first = logs.next(:warn, /negotiated Secp384r1,/).entry.message
          second = logs.next(:warn, /negotiated Secp384r1,/).entry.message
          logs.empty
          warning = "negotiated Secp384r1, not the hybrid post-quantum key exchange X25519MLKEM768: traffic recorded now is open to a future quantum computer"
          [first, second].sort.should eq [
            "TLS client connection to 127.0.0.1 #{warning}",
            "TLS server connection for a client that sent no server name #{warning}",
          ]
        end
      end

      # The server can still be closing the accepted socket after listen returns.
      recording = select
      when socket = listener.completed.receive
        socket
      when timeout(5_u8.seconds)
        fail "The TLS connection did not close"
      end
      client_records = TLS::RecordLayer.new(recording.from_client.rewind)
      server_records = TLS::RecordLayer.new(recording.from_server.rewind)
      initial = read_client_hello(client_records)
      groups = initial.extension(TLS::ExtensionType::SupportedGroups) || fail "ClientHello omitted supported_groups"
      ExtensionCodec.decode_u16_list(groups).should contain(group.value)
      list_of_share_groups(initial).should_not contain(group.value)

      type, body = TLS::Messages.unwrap(server_records.read_handshake_message)
      type.should eq TLS::HandshakeType::ServerHello
      request = TLS::Messages::ServerHello.decode(body)
      request.hello_retry_request?.should be_true
      selection = request.extension(TLS::ExtensionType::KeyShare) || fail "HelloRetryRequest omitted key_share"
      requested_group = ExtensionCodec.decode_selected_group(selection)
      requested_group.should eq group.value

      replacement = read_client_hello(client_records)
      list_of_share_groups(replacement).should eq [requested_group]
    end

    it "verifies the server's certificate by default" do
      server_context, _ = http_tls_context_pair
      with_tls_server(server_context) do |address|
        expect_raises(Crystal::Beryl::TLS::CertificateRejected) do
          HTTP::Client.get("https://#{address}/")
        end
      end
    end

    it "connects when verification is skipped" do
      server_context, client_context = http_tls_context_pair
      with_tls_server(server_context) do |address|
        HTTP::Client.get("https://#{address}/", tls: client_context).body.should eq "ok"
      end
    end

    it "names the TLS 1.3 requirement when the server stops at TLS 1.2" do
      server_context, client_context = http_tls_context_pair
      server_context.add_options(OpenSSL::SSL::Options::NO_TLS_V1_3)
      with_tls_server(server_context) do |address|
        expect_raises(Crystal::Beryl::TLS::Error, /TLS 1\.3/) do
          HTTP::Client.get("https://#{address}/", tls: client_context)
        end
      end
    end

    it "presents the context's client certificate to a server that requires one" do
      with_client_certificate_server do |address, peer_subjects, _|
        uri = URI.parse("https://#{address}/")
        client = HTTP::Client.new(uri, tls: client_certificate_context(has_certificate: true))
        response = client.get("/")
        response.status_code.should eq 200
        response.body.should eq "ok"
        peer_subjects.receive.should eq "CN=http-client-spec"
      end
    end

    it "fails with certificate_required when the context has no client certificate" do
      with_client_certificate_server do |address, _, server_errors|
        uri = URI.parse("https://#{address}/")
        client = HTTP::Client.new(uri, tls: client_certificate_context(has_certificate: false))
        error = expect_raises(Crystal::Beryl::TLS::Error, /CertificateRequired/) do
          client.get("/")
        end
        error.alert_description.should eq Crystal::Beryl::TLS::AlertDescription::CertificateRequired
        server_errors.receive.message.should eq "the client sent no certificate, and this server requires one"
      end
    end

    it "uses the system roots for the default context" do
      HTTP::Client.default_tls_context.verify_mode.should eq Crystal::Beryl::TLS::VerifyMode::Peer
    end
  end

  # A program that requires `openssl` (this spec does, through
  # spec/support/http_tls.cr) can still pass an OpenSSL client context; that
  # connection runs on OpenSSL. The server is Beryl, from `bind_tls`.
  describe "with an OpenSSL client context" do
    it "fetches a page and keeps the context it was given" do
      server_context, _ = http_server_tls_context_pair
      server = HTTP::Server.new { |context| context.response.print "ok" }
      address = server.bind_tls "127.0.0.1", 0, server_context
      spawn { server.listen }
      begin
        _, client_context = ssl_context_pair
        client = HTTP::Client.new("127.0.0.1", address.port, tls: client_context)
        client.get("/").body.should eq "ok"
        client.openssl_tls_context.should be(client_context)
        client.tls?.should be_nil
        client.uses_tls?.should be_true
        expect_raises(NilAssertionError, /use #openssl_tls_context/) { client.tls }
        HTTP::Client.get("https://#{address}/", tls: client_context).body.should eq "ok"
      ensure
        server.close
      end
    end

    it "opens a WebSocket over it" do
      server_context, _ = http_server_tls_context_pair
      handler = HTTP::WebSocketHandler.new do |socket, _context|
        socket.on_message { |message| socket.send("echo #{message}") }
      end
      server = HTTP::Server.new([handler] of HTTP::Handler)
      address = server.bind_tls "127.0.0.1", 0, server_context
      spawn { server.listen }
      begin
        _, client_context = ssl_context_pair
        socket = HTTP::WebSocket.new("127.0.0.1", "/", address.port, tls: client_context)
        replies = Channel(String).new(1)
        socket.on_message do |message|
          replies.send(message)
          socket.close
        end
        socket.send("hi")
        spawn { socket.run }
        replies.receive.should eq "echo hi"
      ensure
        server.close
      end
    end

    it "leaves #tls typed as Beryl's context for every client" do
      client = HTTP::Client.new("example.com", tls: true)
      client.tls.list_of_alpn_protocols << "h2"
      client.tls.list_of_alpn_protocols.should eq ["h2"]
      typeof(client.tls).should eq Crystal::Beryl::TLS::Context::Client
      client.openssl_tls_context.should be_nil
      client.uses_tls?.should be_true
      HTTP::Client.new("example.com").uses_tls?.should be_false
    end

    it "is refused for an http URI" do
      _, client_context = ssl_context_pair
      expect_raises(ArgumentError, "TLS context given for HTTP URI") do
        HTTP::Client.new(URI.parse("http://example.com"), tls: client_context)
      end
    end
  end
end
