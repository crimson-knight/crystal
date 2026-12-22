require "random/secure"
require "../crypto"

module Crystal::Beryl::TLS
  # Where a handshake gets its random values: the hello randoms, session
  # ids, ephemeral keys, PSS salts, ticket nonces and ages, GREASE values.
  #
  # Every value comes from `Random::Secure`. The class is open so that the
  # specs can replay the fixed values of RFC 8448; applications never set
  # it.
  class HandshakeRandomness
    # Returns *bytesize* random bytes.
    def random_bytes(bytesize : Int32) : Bytes
      Random::Secure.random_bytes(bytesize)
    end

    # Returns a new X25519 key.
    def generate_x25519_key : Crypto::V1::X25519::PrivateKey
      Crypto::V1::X25519::PrivateKey.generate
    end

    # Returns a new P-256 key.
    def generate_p256_key : Crypto::V1::P256::PrivateKey
      Crypto::V1::P256::PrivateKey.generate
    end

    # Returns a new P-384 key.
    def generate_p384_key : Crypto::V1::P384::PrivateKey
      Crypto::V1::P384::PrivateKey.generate
    end

    # Returns a new ML-KEM-768 decapsulation key.
    def generate_mlkem768_key : Crypto::V1::MLKEM768::DecapsulationKey
      Crypto::V1::MLKEM768::DecapsulationKey.generate
    end

    # Returns a new ML-KEM-1024 decapsulation key.
    def generate_mlkem1024_key : Crypto::V1::MLKEM1024::DecapsulationKey
      Crypto::V1::MLKEM1024::DecapsulationKey.generate
    end
  end

  # One side of an ephemeral key exchange on a supported group: (EC)DHE,
  # the hybrid of ML-KEM-768 and X25519, or ML-KEM-1024 on its own.
  #
  # The client `generate`s an exchange, sends its `public_key_bytes` and
  # reads the server's share with `shared_secret`. The server answers the
  # client's share with `respond`, which suits a KEM, where the server's
  # share is computed from the client's. Once the shared secret exists,
  # `wipe` overwrites the private keys (plan §4).
  abstract class KeyExchange
    # What a server sends back for the client's share, and the secret the
    # two ends now hold.
    record Response, server_key_exchange : Bytes, shared_secret : Bytes

    getter group : NamedGroup

    def initialize(@group : NamedGroup)
    end

    # Returns a fresh exchange on *group*.
    def self.generate(group : NamedGroup, randomness : HandshakeRandomness) : KeyExchange
      case group
      when NamedGroup::X25519         then X25519Exchange.new(randomness.generate_x25519_key)
      when NamedGroup::Secp256r1      then Secp256r1Exchange.new(randomness.generate_p256_key)
      when NamedGroup::Secp384r1      then Secp384r1Exchange.new(randomness.generate_p384_key)
      when NamedGroup::X25519MLKEM768 then X25519MLKEM768Exchange.new(randomness.generate_mlkem768_key, randomness.generate_x25519_key)
      when NamedGroup::MLKEM1024      then MLKEM1024Exchange.new(randomness.generate_mlkem1024_key)
      else
        raise Error.new("no key exchange on #{group}", AlertDescription::InternalError)
      end
    end

    # Answers the client's *client_key_exchange* on *group* as the server:
    # returns the server's share and the shared secret, or raises
    # `illegal_parameter` for a client share that is malformed or of small
    # order. The server's private keys are wiped before it returns.
    def self.respond(group : NamedGroup, client_key_exchange : Bytes, randomness : HandshakeRandomness) : Response
      if group == NamedGroup::X25519MLKEM768
        X25519MLKEM768Exchange.respond(client_key_exchange, randomness)
      elsif group == NamedGroup::MLKEM1024
        MLKEM1024Exchange.respond(client_key_exchange)
      else
        # (EC)DHE: the server's share is a fresh key of its own.
        exchange = generate(group, randomness)
        begin
          Response.new(exchange.public_key_bytes, exchange.shared_secret(client_key_exchange))
        ensure
          exchange.wipe
        end
      end
    end

    # :nodoc:
    # Decodes an ECDHE share on *group_name*, which §4.2.8.2 requires to
    # be an uncompressed point of *bytesize* bytes, with the block, which
    # raises `Crypto::Error` for a point off the curve. Raises
    # `illegal_parameter` for a share of another length or form, and for
    # one the block refuses: off the curve, a coordinate not below p, or
    # the point at infinity.
    def self.decode_uncompressed_point(peer_key_exchange : Bytes, group_name : String, bytesize : UInt8, & : Bytes -> K) : K forall K
      unless peer_key_exchange.size == bytesize && peer_key_exchange.first? == 4
        raise Error.new("a #{group_name} share that is not an uncompressed point of #{bytesize} bytes", AlertDescription::IllegalParameter)
      end
      begin
        yield peer_key_exchange
      rescue error : Crypto::Error
        raise Error.new("a #{group_name} share off the curve: #{error.message}", AlertDescription::IllegalParameter)
      end
    end

    # The public key as it goes in a key_share entry.
    abstract def public_key_bytes : Bytes

    # Returns the shared secret with the peer's *peer_key_exchange*, or
    # raises `illegal_parameter` for a key that is malformed or of small
    # order (§4.2.8.2, RFC 7748 §6.1).
    abstract def shared_secret(peer_key_exchange : Bytes) : Bytes

    # True once any private key held by this exchange has been wiped.
    abstract def wiped? : Bool

    # Overwrites the private keys with zeros. Calling it again does
    # nothing more; `public_key_bytes` and `shared_secret` raise
    # `Crystal::Beryl::Crypto::KeyWiped` afterward.
    abstract def wipe : Nil

    protected def refuse_if_wiped : Nil
      raise Crypto::KeyWiped.new("this #{@group} key exchange was wiped") if wiped?
    end
  end

  # X25519 (RFC 7748).
  class X25519Exchange < KeyExchange
    def initialize(@private_key : Crypto::V1::X25519::PrivateKey)
      super(NamedGroup::X25519)
    end

    def public_key_bytes : Bytes
      refuse_if_wiped
      @private_key.public_key.to_slice
    end

    def shared_secret(peer_key_exchange : Bytes) : Bytes
      refuse_if_wiped
      unless peer_key_exchange.size == Crypto::V1::X25519::KEY_BYTESIZE
        raise Error.new("an X25519 share of #{peer_key_exchange.size} bytes", AlertDescription::IllegalParameter)
      end
      @private_key.shared_secret(Crypto::V1::X25519::PublicKey.new(peer_key_exchange)) ||
        raise Error.new("an X25519 share of small order", AlertDescription::IllegalParameter)
    end

    # True once the X25519 private key has been wiped.
    def wiped? : Bool
      @private_key.wiped?
    end

    def wipe : Nil
      @private_key.wipe
    end
  end

  # The hybrid of ML-KEM-768 (FIPS 203) and X25519, as
  # draft-ietf-tls-ecdhe-mlkem defines it and Chrome, Cloudflare and
  # OpenSSL 3.5+ ship it. The ML-KEM part comes first in each value:
  #
  # - the client's share is the encapsulation key (1,184 bytes), then its
  #   X25519 public key (32);
  # - the server's share is the ML-KEM ciphertext (1,088 bytes), then its
  #   X25519 public key (32);
  # - the shared secret is the ML-KEM shared secret (32 bytes), then the
  #   X25519 shared secret (32).
  class X25519MLKEM768Exchange < KeyExchange
    alias MLKEM768 = Crypto::V1::MLKEM768

    X25519_KEY_BYTESIZE          = Crypto::V1::X25519::KEY_BYTESIZE
    CLIENT_KEY_EXCHANGE_BYTESIZE = MLKEM768::ENCAPSULATION_KEY_SIZE + X25519_KEY_BYTESIZE
    SERVER_KEY_EXCHANGE_BYTESIZE = MLKEM768::CIPHERTEXT_SIZE + X25519_KEY_BYTESIZE

    def initialize(@decapsulation_key : MLKEM768::DecapsulationKey, @x25519_key : Crypto::V1::X25519::PrivateKey)
      super(NamedGroup::X25519MLKEM768)
    end

    def public_key_bytes : Bytes
      refuse_if_wiped
      Parts.join(@decapsulation_key.encapsulation_key.to_slice, @x25519_key.public_key.to_slice)
    end

    def shared_secret(peer_key_exchange : Bytes) : Bytes
      refuse_if_wiped
      unless peer_key_exchange.size == SERVER_KEY_EXCHANGE_BYTESIZE
        raise Error.new("an X25519MLKEM768 server share of #{peer_key_exchange.size} bytes", AlertDescription::IllegalParameter)
      end
      Parts.join_secrets do |parts|
        parts.x25519_secret = Parts.agree_on_x25519_secret(@x25519_key, peer_key_exchange[MLKEM768::CIPHERTEXT_SIZE, X25519_KEY_BYTESIZE])
        parts.mlkem_secret = @decapsulation_key.decapsulate(peer_key_exchange[0, MLKEM768::CIPHERTEXT_SIZE])
      end
    end

    # True once either the ML-KEM-768 decapsulation key or the X25519 private key has been wiped.
    def wiped? : Bool
      @decapsulation_key.wiped? || @x25519_key.wiped?
    end

    def wipe : Nil
      @decapsulation_key.wipe
      @x25519_key.wipe
    end

    # The server's side: checks the client's encapsulation key (FIPS 203
    # §7.2) and X25519 key, encapsulates to the one and agrees with the
    # other. The server's X25519 key is wiped before it returns.
    def self.respond(client_key_exchange : Bytes, randomness : HandshakeRandomness) : Response
      unless client_key_exchange.size == CLIENT_KEY_EXCHANGE_BYTESIZE
        raise Error.new("an X25519MLKEM768 client share of #{client_key_exchange.size} bytes", AlertDescription::IllegalParameter)
      end
      encapsulation_key = begin
        MLKEM768::EncapsulationKey.new(client_key_exchange[0, MLKEM768::ENCAPSULATION_KEY_SIZE])
      rescue error : Crypto::Error
        raise Error.new("an X25519MLKEM768 client share with an invalid encapsulation key: #{error.message}", AlertDescription::IllegalParameter)
      end
      x25519_key = randomness.generate_x25519_key
      begin
        ciphertext = Bytes.empty
        shared_secret = Parts.join_secrets do |parts|
          parts.x25519_secret = Parts.agree_on_x25519_secret(x25519_key, client_key_exchange[MLKEM768::ENCAPSULATION_KEY_SIZE, X25519_KEY_BYTESIZE])
          encapsulation = encapsulation_key.encapsulate
          parts.mlkem_secret = encapsulation.shared_secret
          ciphertext = encapsulation.ciphertext
        end
        Response.new(Parts.join(ciphertext, x25519_key.public_key.to_slice), shared_secret)
      ensure
        x25519_key.wipe
      end
    end

    # The two halves of the shared secret while they are computed, and the
    # byte work on them.
    private class Parts
      property mlkem_secret : Bytes? = nil
      property x25519_secret : Bytes? = nil

      # Yields a `Parts` for the block to fill in either order, and returns
      # the joined secret. Each half that was computed is wiped however
      # the block ends, so a failure in one leaves no copy of the other.
      def self.join_secrets(& : Parts ->) : Bytes
        parts = Parts.new
        begin
          yield parts
          mlkem_secret = parts.mlkem_secret || raise Error.new("no ML-KEM shared secret")
          x25519_secret = parts.x25519_secret || raise Error.new("no X25519 shared secret")
          join(mlkem_secret, x25519_secret)
        ensure
          parts.mlkem_secret.try { |secret| Crypto::SecretWiping.wipe(secret) }
          parts.x25519_secret.try { |secret| Crypto::SecretWiping.wipe(secret) }
        end
      end

      def self.agree_on_x25519_secret(private_key : Crypto::V1::X25519::PrivateKey, peer_public_key : Bytes) : Bytes
        private_key.shared_secret(Crypto::V1::X25519::PublicKey.new(peer_public_key)) ||
          raise Error.new("an X25519MLKEM768 share whose X25519 key is of small order", AlertDescription::IllegalParameter)
      end

      def self.join(first : Bytes, second : Bytes) : Bytes
        joined = Bytes.new(first.size + second.size)
        first.copy_to(joined)
        second.copy_to(joined + first.size)
        joined
      end
    end
  end

  # ML-KEM-1024 (FIPS 203) on its own, as draft-ietf-tls-mlkem defines it
  # (codepoint 0x0202) and the CNSA 2.0 profile for TLS requires:
  #
  # - the client's share is its encapsulation key (1,568 bytes);
  # - the server's share is the ciphertext (1,568 bytes);
  # - the shared secret is the 32 bytes both ends derive.
  class MLKEM1024Exchange < KeyExchange
    alias MLKEM1024 = Crypto::V1::MLKEM1024

    CLIENT_KEY_EXCHANGE_BYTESIZE = MLKEM1024::ENCAPSULATION_KEY_SIZE
    SERVER_KEY_EXCHANGE_BYTESIZE = MLKEM1024::CIPHERTEXT_SIZE

    def initialize(@decapsulation_key : MLKEM1024::DecapsulationKey)
      super(NamedGroup::MLKEM1024)
    end

    def public_key_bytes : Bytes
      refuse_if_wiped
      @decapsulation_key.encapsulation_key.to_slice
    end

    # Returns the shared secret for the server's ciphertext, or raises
    # `illegal_parameter` when its length is not that of ML-KEM-1024
    # (draft-ietf-tls-mlkem §4.2). A ciphertext of the right length always
    # decapsulates: one that was altered gives a secret the server does not
    # hold (implicit rejection), so the client cannot open the server's
    # first encrypted record and the handshake ends with `bad_record_mac`.
    def shared_secret(peer_key_exchange : Bytes) : Bytes
      refuse_if_wiped
      unless peer_key_exchange.size == SERVER_KEY_EXCHANGE_BYTESIZE
        raise Error.new("an MLKEM1024 server share of #{peer_key_exchange.size} bytes", AlertDescription::IllegalParameter)
      end
      @decapsulation_key.decapsulate(peer_key_exchange)
    end

    # True once the ML-KEM-1024 decapsulation key has been wiped.
    def wiped? : Bool
      @decapsulation_key.wiped?
    end

    def wipe : Nil
      @decapsulation_key.wipe
    end

    # The server's side: checks the client's encapsulation key (FIPS 203
    # §7.2), raising `illegal_parameter` when it fails, and encapsulates to
    # it with fresh randomness from `Random::Secure`.
    def self.respond(client_key_exchange : Bytes) : Response
      unless client_key_exchange.size == CLIENT_KEY_EXCHANGE_BYTESIZE
        raise Error.new("an MLKEM1024 client share of #{client_key_exchange.size} bytes", AlertDescription::IllegalParameter)
      end
      encapsulation_key = begin
        MLKEM1024::EncapsulationKey.new(client_key_exchange)
      rescue error : Crypto::Error
        raise Error.new("an MLKEM1024 client share with an invalid encapsulation key: #{error.message}", AlertDescription::IllegalParameter)
      end
      encapsulation = encapsulation_key.encapsulate
      Response.new(encapsulation.ciphertext, encapsulation.shared_secret)
    end
  end

  # secp256r1 with uncompressed points (§4.2.8.2).
  class Secp256r1Exchange < KeyExchange
    def initialize(@private_key : Crypto::V1::P256::PrivateKey)
      super(NamedGroup::Secp256r1)
    end

    def public_key_bytes : Bytes
      refuse_if_wiped
      @private_key.public_key.to_uncompressed
    end

    def shared_secret(peer_key_exchange : Bytes) : Bytes
      refuse_if_wiped
      peer = KeyExchange.decode_uncompressed_point(peer_key_exchange, "secp256r1", 65_u8) do |encoded|
        Crypto::V1::P256::PublicKey.new(encoded)
      end
      @private_key.shared_secret(peer)
    end

    # True once the P-256 private key has been wiped.
    def wiped? : Bool
      @private_key.wiped?
    end

    def wipe : Nil
      @private_key.wipe
    end
  end

  # secp384r1 with uncompressed points (§4.2.8.2): a share is 0x04, then
  # X and Y of 48 bytes each, 97 bytes in all. Listed last by default, so
  # a connection uses it only when the peer has nothing better, such as a
  # server that takes secp384r1 alone and asks for it with
  # HelloRetryRequest.
  class Secp384r1Exchange < KeyExchange
    # The size of an uncompressed P-384 point.
    SHARE_BYTESIZE = (1 + 2 * Crypto::V1::P384::Arithmetic::BYTESIZE).to_u8

    # Creates a secp384r1 exchange holding *private_key*.
    def initialize(@private_key : Crypto::V1::P384::PrivateKey)
      super(NamedGroup::Secp384r1)
    end

    # Returns the 97-byte uncompressed P-384 public key for a key_share entry.
    def public_key_bytes : Bytes
      refuse_if_wiped
      @private_key.public_key.to_uncompressed
    end

    # Computes the 48-byte secp384r1 shared secret for *peer_key_exchange*, or
    # raises `Error` with `illegal_parameter` when the peer share is not a
    # 97-byte uncompressed point on P-384.
    def shared_secret(peer_key_exchange : Bytes) : Bytes
      refuse_if_wiped
      peer = KeyExchange.decode_uncompressed_point(peer_key_exchange, "secp384r1", SHARE_BYTESIZE) do |encoded|
        Crypto::V1::P384::PublicKey.new(encoded)
      end
      @private_key.shared_secret(peer)
    end

    # True once the P-384 private key has been wiped.
    def wiped? : Bool
      @private_key.wiped?
    end

    # Overwrites the P-384 private scalar with zeros.
    def wipe : Nil
      @private_key.wipe
    end
  end
end
