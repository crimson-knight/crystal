require "digest/sha1"

module Crystal::Digest
  # The stdlib's `::Digest::SHA1`, under the name the compiler and the
  # stdlib's own users (`UUID`, `HTTP::WebSocket`) have always required.
  # Both names reach the one implementation, Beryl's, which links no C
  # library.
  alias SHA1 = ::Digest::SHA1
end
