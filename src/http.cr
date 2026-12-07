require "uri"
require "./http/client"
require "./http/server"
# The umbrella keeps HTTP::Server#bind_tls. Its TLS runs on Beryl, as the
# client's does, so it links no OpenSSL.
require "./http/server/tls"
# The umbrella keeps the HTTP::WebSocket constructors that open a connection;
# the server alone loads only what its handler needs.
require "./http/web_socket"
require "./http/log"
require "./http/common"

# The HTTP module contains `HTTP::Client`, `HTTP::Server` and `HTTP::WebSocket` implementations.
#
# NOTE: To use `HTTP`, you must explicitly import it with `require "http"`
module HTTP
end
