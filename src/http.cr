require "uri"
require "./http/client"
require "./http/server"
# The umbrella keeps HTTP::Server#bind_tls. Its TLS runs on Beryl, as the
# client's does, so it links no OpenSSL unless the program is built with
# -Duse_openssl.
require "./http/server/tls"
require "./http/log"
require "./http/common"

# The HTTP module contains `HTTP::Client`, `HTTP::Server` and `HTTP::WebSocket` implementations.
#
# NOTE: To use `HTTP`, you must explicitly import it with `require "http"`
module HTTP
end
