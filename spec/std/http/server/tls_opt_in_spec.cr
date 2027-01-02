require "../../spec_helper"

# The programs below are built with -Duse_openssl when this spec is, which
# shows the flag no longer changes what they link or which listener runs.
# One example builds its program with the flag in every run.
private IS_BUILT_WITH_USE_OPENSSL_FLAG = {{ flag?(:use_openssl) }}

# `require "http/server"` alone links no OpenSSL; `openssl`, required before
# or after it, or `http/server/tls` adds `HTTP::Server#bind_tls`. Each case is
# its own program, since the answer depends on what the whole program requires.
# Each program gets its own file names, so examples running at once on
# several threads do not overwrite each other's source or executable.
private def run_program(name : String, source : String, *, flags : Array(String) = IS_BUILT_WITH_USE_OPENSSL_FLAG ? %w(-Duse_openssl) : %w()) : String
  with_tempfile("#{name}.cr") do |source_file|
    File.write(source_file, source)
    compile_file(source_file, bin_name: name, flags: flags) do |executable_file|
      output, error = IO::Memory.new, IO::Memory.new
      status = Process.run(executable_file, output: output, error: error)
      fail "program failed (#{status}):\n#{output}\n#{error}" unless status.success?
      output.to_s
    end
  end
end

# Prints: OpenSSL defined, the full HTTP::Client defined (not only its Response
# class, which http/server uses), HTTP::Server#bind_tls defined.
private PROBE = <<-CRYSTAL
  print({{ @top_level.has_constant?("OpenSSL") }}, " ")
  print({{ @top_level.has_constant?("HTTP") && HTTP.has_constant?("Client") && HTTP::Client.has_constant?("TLSClientContext") }}, " ")
  print HTTP::Server.new { }.responds_to?(:bind_tls)
  CRYSTAL

# A client given an OpenSSL context, in a program that requires *list_of_libraries*
# in that order. Prints whether `#openssl_tls_context` is that context, the
# type of `#tls`, and the `TLSClientContext` alias (Beryl's).
private def openssl_client_program(list_of_libraries : Array(String)) : String
  <<-CRYSTAL
    #{list_of_libraries.map { |library| %(require "#{library}") }.join("\n")}
    context = OpenSSL::SSL::Context::Client.new
    client = HTTP::Client.new("example.com", tls: context)
    print client.openssl_tls_context.same?(context), " ", typeof(client.tls), " ", HTTP::Client::TLSClientContext
    CRYSTAL
end

private OPENSSL_CLIENT_OUTPUT = "true Crystal::Beryl::TLS::Context::Client Crystal::Beryl::TLS::Context::Client"

# Four independent groups let workers share the compiler runs while keeping
# the full example names and the order of each import pair.
describe "HTTP::Server TLS as an opt-in" do
  it "leaves OpenSSL out of a program that requires only http/server", tags: %w[slow compile] do
    output = run_program("plain_server", <<-CRYSTAL)
      require "http/server"
      #{PROBE}
      begin
        HTTP::Server.new { }.bind("tls://127.0.0.1:0?key=a&cert=b")
      rescue ex : ArgumentError
        print " ", ex.message
      end
      CRYSTAL
    output.should eq %(false false false Unsupported socket type: tls (TLS needs `require "http/server/tls"` or `require "openssl"`))
  end

  it "leaves OpenSSL and HTTP::Client out of a server that accepts WebSockets", tags: %w[slow compile] do
    output = run_program("websocket_server", <<-CRYSTAL)
      require "http/server"
      require "http/server/handlers/websocket_handler"
      handler = HTTP::WebSocketHandler.new { |socket, _context| socket.send("hello") }
      server = HTTP::Server.new([handler] of HTTP::Handler)
      #{PROBE}
      CRYSTAL
    output.should eq "false false false"
  end

  it "adds the TLS listener when openssl is required after http/server", tags: %w[slow compile] do
    run_program("openssl_after", %(require "http/server"\nrequire "openssl"\n#{PROBE})).should eq "true false true"
  end

  it "adds the TLS listener when openssl is required before http/server", tags: %w[slow compile] do
    run_program("openssl_before", %(require "openssl"\nrequire "http/server"\n#{PROBE})).should eq "true false true"
  end
end

describe "HTTP::Server TLS as an opt-in" do
  # The listener runs on Beryl in every build, so neither brings OpenSSL in.
  it "adds the TLS listener with require \"http/server/tls\"", tags: %w[slow compile] do
    run_program("server_tls", %(require "http/server/tls"\n#{PROBE})).should eq "false false true"
  end

  it "keeps the TLS listener for require \"http\"", tags: %w[slow compile] do
    run_program("http_all", %(require "http"\n#{PROBE})).should eq "false true true"
  end

  # The playground agent opens its connection this way after require "http".
  it "keeps the HTTP::WebSocket constructors that open a connection for require \"http\"", tags: %w[slow compile] do
    output = run_program("http_web_socket", <<-CRYSTAL)
      require "http"
      print typeof(HTTP::WebSocket.new(URI.parse("ws://127.0.0.1:1")))
      CRYSTAL
    output.should eq "HTTP::WebSocket"
  end
end

describe "HTTP::Server TLS as an opt-in" do
  it "keeps bind_tls for an OpenSSL context when the program requires openssl", tags: %w[slow compile] do
    certificate_chain = datapath("openssl", "openssl.crt")
    private_key = datapath("openssl", "openssl.key")
    output = run_program("openssl_context", <<-CRYSTAL)
      require "http"
      require "openssl"
      server = HTTP::Server.new { }
      context = OpenSSL::SSL::Context::Server.new
      context.certificate_chain = #{certificate_chain.inspect}
      context.private_key = #{private_key.inspect}
      print server.bind_tls("127.0.0.1", context).port > 0, " ", HTTP::Server::TLSServerContext
      server.close
      CRYSTAL
    output.should eq "true Crystal::Beryl::TLS::Context::Server"
  end

  # Whatever flags this spec was built with, a program built with
  # -Duse_openssl gets Beryl's contexts and no OpenSSL.
  it "ignores -Duse_openssl", tags: %w[slow compile] do
    output = run_program("use_openssl_flag", <<-CRYSTAL, flags: %w(-Duse_openssl))
      require "http"
      #{PROBE}
      print " ", HTTP::Client::TLSClientContext, " ", HTTP::Server::TLSServerContext
      CRYSTAL
    output.should eq "false true true Crystal::Beryl::TLS::Context::Client Crystal::Beryl::TLS::Context::Server"
  end

  it "keeps HTTP::Client's tls for an OpenSSL context when openssl is required before http/client", tags: %w[slow compile] do
    run_program("client_openssl_before", openssl_client_program(%w(openssl http/client))).should eq OPENSSL_CLIENT_OUTPUT
  end

  it "keeps HTTP::Client's tls for an OpenSSL context when openssl is required after http/client", tags: %w[slow compile] do
    run_program("client_openssl_after", openssl_client_program(%w(http/client openssl))).should eq OPENSSL_CLIENT_OUTPUT
  end
end

describe "HTTP::Server TLS as an opt-in" do
  # A shard that requires openssl/hmac (which loads all of openssl) leaves
  # Beryl-only calls on `#tls` compiling.
  it "keeps #tls Beryl's context in a program that also requires openssl/hmac", tags: %w[slow compile] do
    output = run_program("client_openssl_hmac", <<-CRYSTAL)
      require "http/client"
      require "openssl/hmac"
      client = HTTP::Client.new("example.com", tls: true)
      client.tls.list_of_alpn_protocols << "h2"
      print client.tls.list_of_alpn_protocols, " ", typeof(client.tls)
      CRYSTAL
    output.should eq %(["h2"] Crystal::Beryl::TLS::Context::Client)
  end

  # HTTP::Client speaks TLS through Beryl in every build, so the WebSocket
  # client brings neither OpenSSL nor the TLS listener into the program.
  it "keeps HTTP::Client, without OpenSSL, for require \"http/web_socket\" with http/server", tags: %w[slow compile] do
    output = run_program("web_socket_client", <<-CRYSTAL)
      require "http/server"
      require "http/web_socket"
      #{PROBE}
      # Opening a connection still compiles; the proc is never called.
      connect = ->(uri : String) { HTTP::WebSocket.new(uri) }
      print " ", connect.is_a?(Proc)
      CRYSTAL
    output.should eq "false true false true"
  end
end
