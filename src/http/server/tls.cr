require "../server"
{% if flag?(:use_openssl) %}
  require "./tls/openssl"
{% else %}
  require "crystal/vendor/beryl"
{% end %}

# The TLS listener of `HTTP::Server`.
#
# `require "http/server"` alone links no TLS. These methods, and the
# `tls://` scheme of `HTTP::Server#bind`, are defined once the program
# requires this file (directly, or through `http`) or `openssl`, in either
# order. TLS runs on Beryl (TLS 1.3, written in Crystal; no OpenSSL is
# linked) unless the program is built with `-Duse_openssl`, which selects
# `OpenSSL::SSL::Context::Server` for one release.
#
# ```
# require "http/server"
# require "http/server/tls"
#
# server = HTTP::Server.new { }
# context = HTTP::Server::TLSServerContext.new
# context.certificate_chain = "server.crt"
# context.private_key = "server.key"
# server.bind_tls "127.0.0.1", 8443, context
# ```
#
# A program that also requires `openssl` can still pass an
# `OpenSSL::SSL::Context::Server` to `bind_tls`.
class HTTP::Server
  {% if flag?(:use_openssl) %}
    # The TLS settings type `#bind_tls` and `tls://` URIs use:
    # `OpenSSL::SSL::Context::Server` in a `-Duse_openssl` build.
    alias TLSServerContext = OpenSSL::SSL::Context::Server

    # :nodoc:
    #
    # Builds the context a `tls://` URI describes (`OpenSSL::SSL::Context::Server.from_hash`).
    def self.tls_server_context(params : URI::Params) : TLSServerContext
      TLSServerContext.from_hash(params)
    end
  {% else %}
    # The TLS settings type `#bind_tls` and `tls://` URIs use. TLS runs on
    # Beryl (TLS 1.3, written in Crystal; no OpenSSL is linked) unless the
    # program is built with `-Duse_openssl`, which selects
    # `OpenSSL::SSL::Context::Server` for one release.
    #
    # `certificate_chain=` and `private_key=` are the setters both builds
    # share. Client certificates are asked for with `client_verify_mode=` and
    # `client_ca_certificates=` here, and with `verify_mode=` and
    # `ca_certificates=` on OpenSSL's context.
    #
    # ```
    # context = HTTP::Server::TLSServerContext.new
    # context.certificate_chain = "/path/to/chain.pem" # leaf first
    # context.private_key = "/path/to/server.key"
    #
    # # Ask clients for a certificate issued by one CA (mutual TLS)
    # context.client_verify_mode = :required
    # context.client_ca_certificates = "/path/to/clients-ca.pem"
    # ```
    alias TLSServerContext = Crystal::Beryl::TLS::Context::Server

    # Creates a TLS server (`Crystal::Beryl::TLS::Server`) and adds it as a
    # socket.
    #
    # The TLS server wraps a `TCPServer` listening on `host:port`. Each
    # connection's handshake runs in its own fiber, so a slow client never
    # holds up the accept loop.
    #
    # ```
    # require "http/server"
    # require "http/server/tls"
    #
    # server = HTTP::Server.new { }
    # context = HTTP::Server::TLSServerContext.new
    # context.certificate_chain = "server.crt"
    # context.private_key = "server.key"
    # server.bind_tls "127.0.0.1", 8443, context
    # ```
    def bind_tls(host : String, port : Int32, context : TLSServerContext, reuse_port : Bool = false) : Socket::IPAddress
      tcp_server = TCPServer.new(host, port, reuse_port: reuse_port)
      server = Crystal::Beryl::TLS::Server.new(tcp_server, context)

      begin
        bind(server)
      rescue exc
        server.close
        raise exc
      end

      tcp_server.local_address
    end

    # Creates a TLS server and adds it as a socket.
    #
    # The TLS server wraps a `TCPServer` listening on an unused port on *host*.
    #
    # ```
    # server = HTTP::Server.new { }
    # address = server.bind_tls "127.0.0.1", context
    # ```
    def bind_tls(host : String, context : TLSServerContext) : Socket::IPAddress
      bind_tls(host, 0, context)
    end

    # Creates a TLS server and adds it as a socket.
    #
    # The TLS server wraps a `TCPServer` listening on *address*.
    #
    # ```
    # server = HTTP::Server.new { }
    # address = server.bind_tls Socket::IPAddress.new("127.0.0.1", 8443), context
    # ```
    def bind_tls(address : Socket::IPAddress, context : TLSServerContext) : Socket::IPAddress
      bind_tls(address.address, address.port, context)
    end

    # :nodoc:
    #
    # Builds the context a `tls://` URI describes, taking the parameters
    # `OpenSSL::SSL::Context::Server.from_hash` takes:
    #
    # * `key` *(required)*: path to the private key (PEM).
    # * `cert` *(required)*: path to the certificate chain (PEM, leaf first).
    # * `verify_mode`: `none` or empty (no client certificate, the default),
    #   `peer` (a client certificate is asked for and verified when sent) or
    #   `force-peer` (one is required).
    # * `ca`: path to the PEM file of the CAs that issue client
    #   certificates; required with `peer` and `force-peer`.
    def self.tls_server_context(params : URI::Params) : TLSServerContext
      context = TLSServerContext.new

      private_key = params["key"]? || raise ArgumentError.new("Invalid SSL context: missing private key ('key=')")
      context.private_key = private_key

      certificate_chain = params["cert"]? || raise ArgumentError.new("Invalid SSL context: missing certificate ('cert=')")
      context.certificate_chain = certificate_chain

      verify_mode = params["verify_mode"]?
      case verify_mode
      when "peer"
        context.client_verify_mode = Crystal::Beryl::TLS::ClientVerifyMode::Optional
      when "force-peer"
        context.client_verify_mode = Crystal::Beryl::TLS::ClientVerifyMode::Required
      when "none", nil
        context.client_verify_mode = Crystal::Beryl::TLS::ClientVerifyMode::None
      else
        raise ArgumentError.new("Invalid SSL context: unknown verify mode #{verify_mode.inspect}")
      end

      if client_ca_certificates = params["ca"]?
        if File.directory?(client_ca_certificates)
          raise ArgumentError.new("Invalid SSL context: 'ca=' names a directory; give one PEM file of the client CAs")
        end
        context.client_ca_certificates = client_ca_certificates
      elsif context.client_verify_mode.requests_certificate?
        raise ArgumentError.new("Invalid SSL context: missing CA certificate ('ca=')")
      end

      context
    end

    # Runs the handshake of a connection a `Crystal::Beryl::TLS::Server`
    # accepted, in the connection's own fiber.
    private def tls_handshake_completed?(io : Crystal::Beryl::TLS::Socket::Server) : Bool
      io.accept
      true
    rescue ex
      Log.debug(exception: ex) { "Error during TLS handshake" }
      false
    end
  {% end %}
end

# A program that requires `openssl` keeps `bind_tls` for an
# `OpenSSL::SSL::Context::Server`; a program that requires `openssl` later
# gets it from the end of `openssl.cr`.
{% if !flag?(:use_openssl) && @top_level.has_constant?("OpenSSL") && OpenSSL.has_constant?("SSL") && OpenSSL::SSL.has_constant?("Server") %}
  require "./tls/openssl"
{% end %}
