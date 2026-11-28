require "openssl"
require "../../server"

# `HTTP::Server#bind_tls` for an `OpenSSL::SSL::Context::Server`.
#
# In a `-Duse_openssl` build this is the server's TLS listener. In the
# default build the listener runs on Beryl (`http/server/tls`), and these
# overloads are added when the program also requires `openssl`, so code that
# builds an `OpenSSL::SSL::Context::Server` keeps compiling.
class HTTP::Server
  # Creates an `OpenSSL::SSL::Server` and adds it as a socket.
  #
  # The SSL server wraps a `TCPServer` listening on `host:port`.
  #
  # ```
  # require "http/server"
  # require "openssl"
  #
  # server = HTTP::Server.new { }
  # context = OpenSSL::SSL::Context::Server.new
  # context.certificate_chain = "openssl.crt"
  # context.private_key = "openssl.key"
  # server.bind_tls "127.0.0.1", 8080, context
  # ```
  def bind_tls(host : String, port : Int32, context : OpenSSL::SSL::Context::Server, reuse_port : Bool = false) : Socket::IPAddress
    tcp_server = TCPServer.new(host, port, reuse_port: reuse_port)
    server = OpenSSL::SSL::Server.new(tcp_server, context)
    server.start_immediately = false

    begin
      bind(server)
    rescue exc
      server.close
      raise exc
    end

    tcp_server.local_address
  end

  # Creates an `OpenSSL::SSL::Server` and adds it as a socket.
  #
  # The SSL server wraps a `TCPServer` listening on an unused port on *host*.
  def bind_tls(host : String, context : OpenSSL::SSL::Context::Server) : Socket::IPAddress
    bind_tls(host, 0, context)
  end

  # Creates an `OpenSSL::SSL::Server` and adds it as a socket.
  #
  # The SSL server wraps a `TCPServer` listening on *address*.
  def bind_tls(address : Socket::IPAddress, context : OpenSSL::SSL::Context::Server) : Socket::IPAddress
    bind_tls(address.address, address.port, context)
  end

  # Runs the handshake of a connection accepted by an `OpenSSL::SSL::Server`
  # bound with `start_immediately = false`, in the connection's own fiber.
  private def tls_handshake_completed?(io : OpenSSL::SSL::Socket::Server) : Bool
    io.accept
    true
  rescue ex
    Log.debug(exception: ex) { "Error during SSL handshake" }
    false
  end
end
