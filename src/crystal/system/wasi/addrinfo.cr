module Crystal::System::Addrinfo
  alias Handle = NoReturn

  protected def initialize(addrinfo : Handle)
    # `Socket::Addrinfo` declares these as non-nilable, so they are set before
    # the raise even though WASI never builds an address.
    @family = ::Socket::Family::UNSPEC
    @type = ::Socket::Type::STREAM
    @protocol = ::Socket::Protocol::IP
    @size = 0
    raise NotImplementedError.new("Crystal::System::Addrinfo#initialize: DNS resolution is not available in WASI Preview 1. Networking support will be added when Crystal targets WASI Preview 2.")
  end

  def system_ip_address : ::Socket::IPAddress
    raise NotImplementedError.new("Crystal::System::Addrinfo#system_ip_address: DNS resolution is not available in WASI Preview 1. Networking support will be added when Crystal targets WASI Preview 2.")
  end

  def to_unsafe
    raise NotImplementedError.new("Crystal::System::Addrinfo#to_unsafe: DNS resolution is not available in WASI Preview 1. Networking support will be added when Crystal targets WASI Preview 2.")
  end

  def self.getaddrinfo(domain, service, family, type, protocol, timeout, flags = 0) : Handle
    # Stops the build of a program that calls this, at compile time, so the
    # boundary is heard before anything runs (WASM.md lists every boundary).
    {% raise "wasm32-wasi has no sockets: WASI preview 1 cannot open a connection or resolve a name, so TCPSocket, TCPServer, UDPSocket, UNIXSocket, Socket::Addrinfo and HTTP::Client do not work on this target. Have the host fetch the data and pass it in through an imported fun (WASM.md, Networking)." %}
  end

  def self.next_addrinfo(addrinfo : Handle) : Handle
    raise NotImplementedError.new("Crystal::System::Addrinfo.next_addrinfo: DNS resolution is not available in WASI Preview 1. Networking support will be added when Crystal targets WASI Preview 2.")
  end

  def self.free_addrinfo(addrinfo : Handle)
    raise NotImplementedError.new("Crystal::System::Addrinfo.free_addrinfo: DNS resolution is not available in WASI Preview 1. Networking support will be added when Crystal targets WASI Preview 2.")
  end
end
