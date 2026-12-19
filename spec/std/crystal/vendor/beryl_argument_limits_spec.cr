require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl"

private alias Crypto = Crystal::Beryl::Crypto
private alias AESGCM = Crystal::Beryl::Crypto::V1::AESGCM
private alias X25519 = Crystal::Beryl::Crypto::V1::X25519
private alias TLS = Crystal::Beryl::TLS

describe AESGCM do
  key = Bytes.new(16, 7_u8)
  nonce = Bytes.new(AESGCM::NONCE_BYTESIZE, 1_u8)

  # NIST SP 800-38D Appendix C, Table 1: a 4-byte tag allows 2^10 bytes of
  # message and associated data per packet.
  describe "#encrypt with a 4-byte tag" do
    it "accepts 1,024 bytes of message" do
      cipher = AESGCM.new(key, tag_bytesize: 4)
      cipher.encrypt(Bytes.new(1_024), nonce: nonce).size.should eq 1_028
    end

    it "accepts 1,024 bytes split between message and associated data" do
      cipher = AESGCM.new(key, tag_bytesize: 4)
      cipher.encrypt(Bytes.new(1_000), nonce: nonce, associated_data: Bytes.new(24)).size.should eq 1_004
    end

    it "refuses 1,025 bytes of message" do
      cipher = AESGCM.new(key, tag_bytesize: 4)
      error = expect_raises(Crypto::MessageTooLong) { cipher.encrypt(Bytes.new(1_025), nonce: nonce) }
      error.message.should eq "AES-GCM with a 4-byte tag takes at most 1024 bytes of message and associated data, not 1025"
    end

    it "refuses 1,025 bytes of associated data alone" do
      cipher = AESGCM.new(key, tag_bytesize: 4)
      error = expect_raises(Crypto::MessageTooLong) { cipher.encrypt(Bytes.empty, nonce: nonce, associated_data: Bytes.new(1_025)) }
      error.message.should eq "AES-GCM with a 4-byte tag takes at most 1024 bytes of message and associated data, not 1025"
    end
  end

  # NIST SP 800-38D Appendix C, Table 2: an 8-byte tag allows 2^15 bytes.
  describe "#encrypt with an 8-byte tag" do
    it "accepts 32,768 bytes and refuses 32,769" do
      cipher = AESGCM.new(key, tag_bytesize: 8)
      cipher.encrypt(Bytes.new(32_768), nonce: nonce).size.should eq 32_776
      error = expect_raises(Crypto::MessageTooLong) { cipher.encrypt(Bytes.new(32_769), nonce: nonce) }
      error.message.should eq "AES-GCM with an 8-byte tag takes at most 32768 bytes of message and associated data, not 32769"
    end
  end

  # NIST SP 800-38D Appendix C, Table 1: a 4-byte tag allows 2^11
  # authenticated decryptions under one key.
  describe "#decrypt with a 4-byte tag" do
    it "accepts the 2,048th decryption and refuses the 2,049th" do
      cipher = AESGCM.new(key, tag_bytesize: 4)
      sealed = cipher.encrypt("message", nonce: nonce)
      2_048.times { cipher.decrypt(sealed, nonce: nonce).should eq "message".to_slice }
      error = expect_raises(Crypto::InvocationLimitReached) { cipher.decrypt(sealed, nonce: nonce) }
      error.message.should eq "AES-GCM with a 4-byte tag allows at most 2048 decryptions under one key (SP 800-38D Appendix C)"
    end
  end

  describe "#decrypt with a 16-byte tag" do
    it "has no packet or decryption limit below the AEAD ones" do
      cipher = AESGCM.new(key)
      sealed = cipher.encrypt(Bytes.new(32_769), nonce: nonce)
      cipher.decrypt(sealed, nonce: nonce).should eq Bytes.new(32_769)
    end
  end
end

describe X25519::PrivateKey do
  secret = Bytes.new(32, 9_u8)

  describe "#wipe" do
    it "moves the key from usable to wiped, after which use raises KeyWiped" do
      key = X25519::PrivateKey.new(secret)
      peer = X25519::PrivateKey.new(Bytes.new(32, 5_u8)).public_key
      key.wiped?.should be_false
      key.public_key
      key.wipe
      key.wiped?.should be_true
      key.to_slice.should eq Bytes.new(32)
      expect_raises(Crypto::KeyWiped, "this X25519 private key was wiped") { key.public_key }
      expect_raises(Crypto::KeyWiped, "this X25519 private key was wiped") { key.shared_secret(peer) }
      expect_raises(Crypto::KeyWiped, "this X25519 private key was wiped") { key.dup }
    end
  end

  describe "#dup" do
    it "returns a copy with its own storage that outlives wiping the original" do
      original = X25519::PrivateKey.new(secret)
      expected_public_key = original.public_key
      copy = original.dup
      original.wipe
      copy.wiped?.should be_false
      copy.to_slice.should eq secret
      copy.public_key.should eq expected_public_key
    end
  end
end

describe TLS::Limits do
  describe ".new" do
    it "keeps the 10-second handshake timeout when none is given" do
      TLS::Limits.new.handshake_timeout.should eq 10.seconds
    end

    it "accepts the smallest positive handshake timeout" do
      TLS::Limits.new(handshake_timeout: 1.nanosecond).handshake_timeout.should eq 1.nanosecond
    end

    it "refuses a zero handshake timeout" do
      expect_raises(ArgumentError, "a handshake timeout must be positive") { TLS::Limits.new(handshake_timeout: Time::Span.zero) }
    end

    it "refuses a negative handshake timeout" do
      expect_raises(ArgumentError, "a handshake timeout must be positive") { TLS::Limits.new(handshake_timeout: -1.nanosecond) }
    end
  end
end

# RFC 8446 section 7.1, HKDF-Expand-Label: a two-byte length, a label of 0
# to 249 bytes after the "tls13 " prefix and a context of 0 to 255 bytes.
describe TLS::KeySchedule do
  hash = TLS::HashAlgorithm::SHA256
  secret = Bytes.new(32, 3_u8)

  describe ".expand_label" do
    it "accepts an output length of 0" do
      TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.empty, 0).should eq Bytes.empty
    end

    it "accepts the largest output SHA-256 HKDF gives, 8,160 bytes" do
      TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.empty, 8_160).size.should eq 8_160
    end

    it "refuses 8,161 bytes from SHA-256 HKDF" do
      expect_raises(Crypto::DerivedKeyTooLong, "HKDF on this hash gives at most 8160 bytes, not 8161") do
        TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.empty, 8_161)
      end
    end

    it "refuses an output length below 0" do
      expect_raises(ArgumentError, "an output length of -1 bytes") do
        TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.empty, -1)
      end
    end

    it "refuses an output length past the two-byte field, 65,536" do
      expect_raises(ArgumentError, "an output length of 65536 bytes") do
        TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.empty, 65_536)
      end
    end

    it "accepts an empty label and a 249-byte label" do
      TLS::KeySchedule.expand_label(hash, secret, "", Bytes.empty, 32).size.should eq 32
      TLS::KeySchedule.expand_label(hash, secret, "a" * 249, Bytes.empty, 32).size.should eq 32
    end

    it "refuses a 250-byte label" do
      expect_raises(ArgumentError, "a label of 250 bytes") do
        TLS::KeySchedule.expand_label(hash, secret, "a" * 250, Bytes.empty, 32)
      end
    end

    it "accepts a 255-byte context and refuses a 256-byte one" do
      TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.new(255), 32).size.should eq 32
      expect_raises(ArgumentError, "a context of 256 bytes") do
        TLS::KeySchedule.expand_label(hash, secret, "key", Bytes.new(256), 32)
      end
    end
  end
end
