module Crystal::Beryl::Crypto
  # :nodoc:
  #
  # The places where a value computed from secrets is allowed to decide what
  # the code does next. The main kind is the verdict on a message that
  # arrived from outside (its tag matched or not, its padding was well
  # formed or not), and on a key or a computation that must not be used
  # (an RSA key whose parts do not belong together, a private-key result
  # that fails its check). The caller learns that verdict anyway, since it
  # is the return value or the error raised. Two more kinds: a result about
  # to be returned (the two halves of a signature, on their way into the
  # signature encoder), and a value that is public by nature but was read
  # from a buffer the checks treat as secret (see
  # `reveal(public_value : UInt64)`).
  #
  # Every such decision passes through this module, so the constant-time
  # checks can tell an intended verdict from a leak, and a reader can list
  # them with one search.
  module Declassification
    # Returns *verdict* unchanged. The value passes through an empty piece
    # of inline assembly, so the optimizer cannot see through the call or
    # remove it, and the call is still there in the compiled code.
    @[NoInline]
    def self.reveal(verdict : Bool) : Bool
      reveal(verdict ? 1_u32 : 0_u32) == 1_u32
    end

    # Returns *published* unchanged: bytes computed from secrets that are
    # about to be handed out, such as the two halves of a signature, on
    # their way into code written for public data (the signature encoder).
    # The address passes through the same empty assembly as a verdict does,
    # so the compiled caller reads the published bytes through what this
    # call returned and not through the secret buffer it passed in.
    @[NoInline]
    def self.reveal(published : Bytes) : Bytes
      address = published.to_unsafe.address
      revealed = 0_u64
      asm("" : "=r"(revealed) : "0"(address) :: "volatile")
      Bytes.new(Pointer(UInt8).new(revealed), published.size, read_only: published.read_only?)
    end

    # Returns *padding_bytesize* unchanged: the number of padding bytes at the
    # end of a decrypted message, or zero when the padding is malformed. The
    # caller learns it from the length of the plaintext it gets back.
    @[NoInline]
    def self.reveal(padding_bytesize : UInt32) : UInt32
      revealed = 0_u32
      asm("" : "=r"(revealed) : "0"(padding_bytesize) :: "volatile")
      revealed
    end

    # Returns *public_value* unchanged. Three kinds of value come through
    # here: a component of an RSA public key (the modulus's size and low
    # bit, the public exponent), public by definition but read from a byte
    # buffer, which the checks treat as secret; the bit length of an RSA
    # prime, which sets the sizes the arithmetic works in, as BearSSL also
    # lets it (`br_i31_decode` returns it, and the loop counts follow it);
    # and an AES-CTR counter block, which travels beside the ciphertext and
    # decides where a message is cut so the counter can carry.
    @[NoInline]
    def self.reveal(public_value : UInt64) : UInt64
      revealed = 0_u64
      asm("" : "=r"(revealed) : "0"(public_value) :: "volatile")
      revealed
    end
  end
end
