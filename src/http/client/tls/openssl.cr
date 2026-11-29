require "openssl"
require "../tls"

# `HTTP::Client` and `HTTP::WebSocket` with an `OpenSSL::SSL::Context::Client`.
#
# TLS runs on Beryl (`HTTP::Client::TLSClientContext`) by default. This
# overload is added when the program also requires `openssl`, before or after
# `http/client`, so code that passes an `OpenSSL::SSL::Context::Client` as
# `tls` keeps working; that connection then runs on OpenSSL.
#
# ```
# require "http/client"
# require "openssl"
#
# context = OpenSSL::SSL::Context::Client.new
# context.ca_certificates = "/path/to/ca.pem"
# HTTP::Client.get("https://example.com", tls: context)
# ```
class HTTP::Client
  # :nodoc:
  #
  # Runs the TLS handshake over *io* with OpenSSL.
  def self.open_tls_socket(io : IO, context : OpenSSL::SSL::Context::Client, hostname : String) : OpenSSL::SSL::Socket::Client
    OpenSSL::SSL::Socket::Client.new(io, context: context, sync_close: true, hostname: hostname)
  end
end
