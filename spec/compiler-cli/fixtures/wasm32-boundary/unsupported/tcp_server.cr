# error: wasm32-wasi has no sockets
require "socket"

TCPServer.new("127.0.0.1", 8080)
