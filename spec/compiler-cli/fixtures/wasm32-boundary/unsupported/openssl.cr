require "openssl"

puts OpenSSL::Digest.new("SHA256").update("abc").final.hexstring
