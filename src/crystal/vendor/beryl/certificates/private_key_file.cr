require "../crypto"
require "../crypto/secret_wiping"
require "./subject_public_key"

module Crystal::Beryl::Certificates
  # The private key types a key file can hold that Beryl signs with.
  alias SigningKey = Crypto::V1::RSA::PrivateKey | Crypto::V1::P256::PrivateKey | Crypto::V1::Ed25519::SigningKey |
                     Crypto::V1::MLDSA44::SigningKey | Crypto::V1::MLDSA65::SigningKey | Crypto::V1::MLDSA87::SigningKey

  # Reads private keys from the files TLS servers are configured with:
  # PKCS #8 (`PRIVATE KEY`, RFC 5958), SEC 1 (`EC PRIVATE KEY`, RFC 5915)
  # and PKCS #1 (`RSA PRIVATE KEY`, RFC 8017 Appendix A.1.2), in PEM or DER.
  #
  # ```
  # key = Crystal::Beryl::Certificates::PrivateKeyFile.read_pem(File.read("server.key"))
  # ```
  #
  # Keys: RSA with two primes, 2,048 to 4,096 bits; P-256; Ed25519; ML-DSA-44,
  # ML-DSA-65 and ML-DSA-87 in the three forms of RFC 9881 §6 (the seed, the
  # expanded key, or both).
  # Encrypted PKCS #8 files are not read. The DER Beryl decodes from PEM is
  # wiped once the key is built; the caller owns, and should wipe, the text
  # or bytes it hands in. The lengths in a key's DER are public (they are
  # in the file's size), so reading them is not a secret-dependent branch
  # beyond what the file already shows.
  module PrivateKeyFile
    alias DER = Encoding::DER

    # Reads the first private key block in the PEM *text*.
    def self.read_pem(text : String) : SigningKey
      block = Encoding::PEM.decode_blocks(text).find { |candidate| {"PRIVATE KEY", "EC PRIVATE KEY", "RSA PRIVATE KEY"}.includes?(candidate.label) }
      raise MalformedCertificate.new("no PRIVATE KEY, EC PRIVATE KEY or RSA PRIVATE KEY block") unless block

      begin
        case block.label
        when "EC PRIVATE KEY"  then read_elliptic_curve_der(block.bytes)
        when "RSA PRIVATE KEY" then read_rsa_der(block.bytes)
        else                        read_der(block.bytes)
        end
      ensure
        Crypto::SecretWiping.wipe(block.bytes)
      end
    rescue error : Encoding::Error
      raise MalformedCertificate.new("the key file is malformed: #{error.message}")
    end

    # Reads a DER PKCS #8 PrivateKeyInfo (RFC 5958 OneAsymmetricKey).
    def self.read_der(bytes : Bytes) : SigningKey
      reader = DER::Reader.new(bytes)
      key = reader.read_sequence do |info|
        version = info.read_small_integer
        raise UnsupportedKey.new("PKCS #8 version #{version}") unless version == 0 || version == 1
        algorithm, parameters = info.read_sequence do |identifier|
          {identifier.read_object_identifier, identifier.at_end? ? nil : identifier.read_element}
        end
        private_key = info.read_octet_string
        # Attributes [0] and the public key [1] (version 2) are skipped.
        until info.at_end?
          info.read_element
        end

        case algorithm
        when ObjectIdentifiers::RSA_ENCRYPTION
          read_rsa_der(private_key)
        when ObjectIdentifiers::ELLIPTIC_CURVE_PUBLIC_KEY
          raise UnsupportedKey.new("an EC key without a named curve") unless parameters && parameters.tag == DER::OBJECT_IDENTIFIER
          read_elliptic_curve_der(private_key, DER::ObjectIdentifier.new(parameters.content))
        when ObjectIdentifiers::ED25519
          raise UnsupportedKey.new("an Ed25519 key with algorithm parameters") if parameters
          seed = DER::Reader.new(private_key).read_octet_string
          raise UnsupportedKey.new("an Ed25519 key of #{seed.size} bytes") unless seed.size == Crypto::V1::Ed25519::SEED_BYTESIZE
          Crypto::V1::Ed25519::SigningKey.new(seed)
        when ObjectIdentifiers::ML_DSA_44
          raise UnsupportedKey.new("an ML-DSA key with algorithm parameters") if parameters
          read_module_lattice_signing_key(Crypto::V1::MLDSA44::SigningKey, private_key)
        when ObjectIdentifiers::ML_DSA_65
          raise UnsupportedKey.new("an ML-DSA key with algorithm parameters") if parameters
          read_module_lattice_signing_key(Crypto::V1::MLDSA65::SigningKey, private_key)
        when ObjectIdentifiers::ML_DSA_87
          raise UnsupportedKey.new("an ML-DSA key with algorithm parameters") if parameters
          read_module_lattice_signing_key(Crypto::V1::MLDSA87::SigningKey, private_key)
        else
          raise UnsupportedKey.new("the key algorithm #{algorithm}")
        end
      end
      reader.finish
      key
    rescue error : Encoding::Error
      raise MalformedCertificate.new("the PKCS #8 key is malformed: #{error.message}")
    rescue error : Crypto::Error
      raise UnsupportedKey.new("the key is refused: #{error.message}")
    end

    # Reads an ML-DSA private key (RFC 9881 §6), a CHOICE told apart by its
    # tag: the 32-byte seed under [0], the expanded key as an OCTET STRING,
    # or a SEQUENCE of both. With both, the expanded key must be the one
    # the seed generates, byte for byte, or the key is refused as malformed
    # (the consistency check of RFC 9881 §8.2). An expanded key on its own
    # passes the checks of `SigningKey.new`: its t₀ and tr must be what its
    # ρ, s₁ and s₂ determine.
    private def self.read_module_lattice_signing_key(key_type : T.class, private_key : Bytes) : T forall T
      reader = DER::Reader.new(private_key)
      element = reader.read_element
      reader.finish
      case element.tag
      when DER::Tag.context_specific(0, is_constructed: false)
        key_type.from_seed(element.content)
      when DER::OCTET_STRING
        key_type.new(element.content)
      when DER::SEQUENCE
        seed, expanded = reader.enter(element) { |both| {both.read_octet_string, both.read_octet_string} }
        key = key_type.from_seed(seed)
        generated = key.to_slice
        is_consistent = generated.size == expanded.size && ::Crypto::Subtle.constant_time_compare(generated, expanded)
        Crypto::SecretWiping.wipe(generated)
        unless is_consistent
          key.wipe
          raise MalformedCertificate.new("the ML-DSA key's expanded form is not the one its seed generates (RFC 9881 §8.2)")
        end
        key
      else
        raise MalformedCertificate.new("an ML-DSA private key is a seed, an expanded key or both (RFC 9881 §6)")
      end
    end

    # Reads a DER ECPrivateKey (RFC 5915). *curve* is the curve the
    # enclosing PKCS #8 names; a SEC 1 file names it itself.
    def self.read_elliptic_curve_der(bytes : Bytes, curve : DER::ObjectIdentifier? = nil) : SigningKey
      reader = DER::Reader.new(bytes)
      key = reader.read_sequence do |sequence|
        version = sequence.read_small_integer
        raise UnsupportedKey.new("ECPrivateKey version #{version}") unless version == 1
        scalar = sequence.read_octet_string
        named_curve = curve
        if parameters = sequence.read_optional_element(DER::Tag.context_specific(0, is_constructed: true))
          inner_curve = sequence.enter(parameters, &.read_object_identifier)
          raise UnsupportedKey.new("the key names two different curves") if named_curve && named_curve != inner_curve
          named_curve = inner_curve
        end
        sequence.read_optional_element(DER::Tag.context_specific(1, is_constructed: true))
        raise UnsupportedKey.new("an EC key without a named curve") unless named_curve
        raise UnsupportedKey.new("the curve #{named_curve}; Beryl signs with P-256") unless named_curve == ObjectIdentifiers::SECP256R1
        Crypto::V1::P256::PrivateKey.new(scalar)
      end
      reader.finish
      key
    rescue error : Encoding::Error
      raise MalformedCertificate.new("the EC key is malformed: #{error.message}")
    rescue error : Crypto::Error
      raise UnsupportedKey.new("the key is refused: #{error.message}")
    end

    # Reads a DER RSAPrivateKey (RFC 8017 Appendix A.1.2), two primes only.
    def self.read_rsa_der(bytes : Bytes) : SigningKey
      reader = DER::Reader.new(bytes)
      key = reader.read_sequence do |sequence|
        version = sequence.read_small_integer
        raise UnsupportedKey.new("an RSA key with more than two primes") unless version == 0
        Crypto::V1::RSA::PrivateKey.new(
          modulus: sequence.read_unsigned_integer_bytes,
          public_exponent: sequence.read_unsigned_integer_bytes,
          private_exponent: sequence.read_unsigned_integer_bytes,
          first_prime: sequence.read_unsigned_integer_bytes,
          second_prime: sequence.read_unsigned_integer_bytes,
          first_prime_exponent: sequence.read_unsigned_integer_bytes,
          second_prime_exponent: sequence.read_unsigned_integer_bytes,
          coefficient: sequence.read_unsigned_integer_bytes,
        )
      end
      reader.finish
      key
    rescue error : Encoding::Error
      raise MalformedCertificate.new("the RSA key is malformed: #{error.message}")
    rescue error : Crypto::Error
      raise UnsupportedKey.new("the key is refused: #{error.message}")
    end
  end
end
