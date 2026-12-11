# error: wasm32-wasi has no sockets
require "socket"

TCPSocket.new("example.com", 80)
