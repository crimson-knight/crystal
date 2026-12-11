require "socket"

Socket::Addrinfo.resolve("example.com", 80, type: Socket::Type::STREAM)
