# error: wasm32-wasi has no sockets
require "http/client"

HTTP::Client.get("http://example.com/")
