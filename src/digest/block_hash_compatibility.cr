# crystal: strict

require "./digest"

# :nodoc:
#
# What `Digest::MD5`, `Digest::SHA1` and the SHA-2 classes keep from the
# time they subclassed `OpenSSL::Digest`: a buffer of the wrong size given to
# `#final(dst)` raises `ArgumentError`, as it did then. The hash functions
# themselves are Beryl's (`Crystal::Beryl::Crypto`), which link no C library.
module Digest::BlockHashCompatibility
  private def final_impl(dst : Bytes) : Nil
    unless dst.bytesize == digest_size
      raise ArgumentError.new("Incorrect data size: #{dst.bytesize}, expected: #{digest_size}")
    end
    super
  end
end
