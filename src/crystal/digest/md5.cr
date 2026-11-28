require "digest/md5"

module Crystal::Digest
  # The stdlib's `::Digest::MD5`, under the name the compiler and the
  # stdlib's own users (`UUID`, `HTTP::WebSocket`) have always required.
  # Both names reach the one implementation, Beryl's, which links no C
  # library.
  alias MD5 = ::Digest::MD5
end
