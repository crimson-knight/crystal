require "./wasm_boundary"
require "uri"
require "http/request"
require "http/headers"

# What a module can do with networking data without a network: parse URIs
# and HTTP messages it receives from its host.
WasmBoundary.observe("network.parse_only") do
  uri = URI.parse("https://example.com:8443/path?q=1")
  request = HTTP::Request.from_io(IO::Memory.new("GET /items?id=4 HTTP/1.1\r\nHost: example.com\r\n\r\n"))
  if uri.port == 8443 && request.is_a?(HTTP::Request) && request.query_params["id"] == "4"
    {"works", "URI and HTTP::Request parsing, with no socket"}
  else
    {"no", "parsing failed"}
  end
end
