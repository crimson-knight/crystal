require "digest/sha256"

module Crystal::Digest
  # The stdlib's `::Digest::SHA256`, under the name the compiler and the
  # stdlib's own users (`UUID`, `HTTP::WebSocket`) have always required.
  # Both names reach the one implementation, Beryl's, which links no C
  # library.
  alias SHA256 = ::Digest::SHA256
end
