# crystal: strict

require "openssl"
require "../../client"

# `HTTP::Client` and `HTTP::WebSocket` with an `OpenSSL::SSL::Context::Client`.
#
# TLS runs on Beryl (`HTTP::Client::TLSClientContext`) by default. These
# methods are added when the program also requires `openssl`, before or after
# `http/client`, so code that passes an `OpenSSL::SSL::Context::Client` as
# `tls` keeps working; that connection then runs on OpenSSL. `#tls` stays
# Beryl's context in every program; the OpenSSL context is held apart, in
# `#openssl_tls_context`.
#
# ```
# require "http/client"
# require "openssl"
#
# context = OpenSSL::SSL::Context::Client.new
# context.ca_certificates = "/path/to/ca.pem"
# client = HTTP::Client.new("example.com", tls: context)
# client.openssl_tls_context # => context
# client.get("/")
# ```
class HTTP::Client
  # Returns the `OpenSSL::SSL::Context::Client` this client was given as
  # `tls`, or `nil` when it was given none (no TLS, or a `TLSClientContext`).
  #
  # Changes made after the initial request will have no effect.
  getter openssl_tls_context : OpenSSL::SSL::Context::Client?

  protected def self.beryl_tls_context_for(tls : OpenSSL::SSL::Context::Client) : Nil
    nil
  end

  @[Override]
  private def remember_openssl_tls_context(tls : TLSContext) : Nil
    @openssl_tls_context = tls.as?(OpenSSL::SSL::Context::Client)
  end

  # Returns this client's `TLSClientContext`. Raises `NilAssertionError`
  # when the client has none; for a client given an
  # `OpenSSL::SSL::Context::Client`, the message points at
  # `#openssl_tls_context`.
  @[Override]
  def tls : TLSClientContext
    if @openssl_tls_context && @tls.nil?
      raise NilAssertionError.new("#{self.class}#tls is the Beryl context, and this client was given an OpenSSL::SSL::Context::Client: use #openssl_tls_context")
    end
    previous_def
  end

  @[Override]
  private def tls_context_for_connection : TLSClientContext | OpenSSL::SSL::Context::Client | Nil
    @openssl_tls_context || @tls
  end

  # :nodoc:
  #
  # Runs the TLS handshake over *io* with OpenSSL.
  def self.open_tls_socket(io : IO, context : OpenSSL::SSL::Context::Client, hostname : String) : OpenSSL::SSL::Socket::Client
    OpenSSL::SSL::Socket::Client.new(io, context: context, sync_close: true, hostname: hostname)
  end
end
