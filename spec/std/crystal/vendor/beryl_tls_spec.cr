require "../../spec_helper"
require "log/spec"
require "socket"
require "../../../../src/crystal/vendor/beryl"

private alias TLS = Crystal::Beryl::TLS
private alias P256 = Crystal::Beryl::Crypto::V1::P256
private alias P384 = Crystal::Beryl::Crypto::V1::P384

private class CustomWebVerifier < TLS::WebPkiVerifier
end

private class CustomClientVerifier < TLS::ClientCertificateVerifier
end

private def check_accepted_protocol(protocol : String) : Array(String)
  context = TLS::Context::Client.new
  context.alpn_protocol = protocol
  context.list_of_alpn_protocols.should eq [protocol]
  context.list_of_alpn_protocols = ["h2", protocol]
  context.list_of_alpn_protocols.should eq ["h2", protocol]
  context.alpn_protocols = [protocol, "h2"]
  context.list_of_alpn_protocols
end

private def check_rejected_protocol(protocol : String, message : String) : Array(String)
  context = TLS::Context::Client.new
  context.list_of_alpn_protocols = ["http/1.1"]

  error = expect_raises(ArgumentError) { context.alpn_protocol = protocol }
  error.message.should eq message
  context.list_of_alpn_protocols.should eq ["http/1.1"]

  error = expect_raises(ArgumentError) { context.list_of_alpn_protocols = ["h2", protocol] }
  error.message.should eq message
  context.list_of_alpn_protocols.should eq ["http/1.1"]

  error = expect_raises(ArgumentError) { context.alpn_protocols = ["h2", protocol] }
  error.message.should eq message
  context.list_of_alpn_protocols
end

describe TLS::NamedGroup do
  it "supports P-384 by name and wire value" do
    TLS::NamedGroup::Secp384r1.supported?.should be_true
    TLS::NamedGroup.supported_value?(0x0018_u16).should be_true
  end

  it "rejects unsupported P-521 and brainpoolP256r1 groups and the reserved zero value" do
    TLS::NamedGroup::Secp521r1.supported?.should be_false
    TLS::NamedGroup.supported_value?(0x0019_u16).should be_false
    TLS::NamedGroup.supported_value?(0x001a_u16).should be_false
    TLS::NamedGroup.supported_value?(0_u16).should be_false
  end
end

describe TLS::Context do
  it "offers P-384 last on both sides and reserves its share for retry" do
    client = TLS::Context::Client.new
    hybrid = TLS::NamedGroup::X25519MLKEM768
    groups = [hybrid, TLS::NamedGroup::X25519, TLS::NamedGroup::Secp256r1, TLS::NamedGroup::Secp384r1]
    client.list_of_groups.should eq groups
    TLS::Context::Server.new.list_of_groups.should eq groups
    client.list_of_key_share_groups.should eq [hybrid, TLS::NamedGroup::X25519]
  end

  describe "ALPN configuration" do
    it "clears the offer with an empty list through either list setter" do
      client = TLS::Context::Client.new
      client.list_of_alpn_protocols = ["h2"]
      client.list_of_alpn_protocols.should eq ["h2"]
      client.alpn_protocols = [] of String
      client.list_of_alpn_protocols.should be_empty
      client.alpn_protocols = ["h2"]
      client.list_of_alpn_protocols.should eq ["h2"]
      client.list_of_alpn_protocols = [] of String
      client.list_of_alpn_protocols.should be_empty
    end

    it "accepts a one-byte name through all three setters" do
      protocol = "a"
      check_accepted_protocol(protocol).should eq [protocol, "h2"]
    end

    it "accepts a 255-byte name through all three setters" do
      protocol = "é" * 127_u8 + "a"
      check_accepted_protocol(protocol).should eq [protocol, "h2"]
    end

    it "rejects an empty name without replacing the configured protocols" do
      check_rejected_protocol("", "an ALPN protocol name must be 1 to 255 bytes, not 0").should eq ["http/1.1"]
    end

    it "rejects a 256-byte name without replacing the configured protocols" do
      check_rejected_protocol("é" * 128_u8, "an ALPN protocol name must be 1 to 255 bytes, not 256").should eq ["http/1.1"]
    end
  end
end

describe TLS::CertificateVerifier do
  store = Crystal::Beryl::Certificates::TrustStore.new([] of Crystal::Beryl::Certificates::Certificate)

  it "requires a WebPkiVerifier subclass to declare trust-anchor validation itself" do
    TLS::WebPkiVerifier.new(store).validates_chain_to_trust_anchor?.should be_true
    verifier = CustomWebVerifier.new(store)
    verifier.validates_chain_to_trust_anchor?.should be_false
    client = TLS::Context::Client.new
    client.certificate_verifier = verifier
    error = expect_raises(TLS::Error) { client.require_cnsa_2_profile }
    error.message.should eq "the CNSA 2.0 profile cannot be applied to this context: its certificate verifier (#{CustomWebVerifier}) does not validate a chain to a trust anchor"
  end

  it "requires a ClientCertificateVerifier subclass to declare trust-anchor validation itself" do
    TLS::ClientCertificateVerifier.new(store).validates_chain_to_trust_anchor?.should be_true
    verifier = CustomClientVerifier.new(store)
    verifier.validates_chain_to_trust_anchor?.should be_false
    server = TLS::Context::Server.new
    server.client_verify_mode = :required
    server.client_certificate_verifier = verifier
    error = expect_raises(TLS::Error) { server.require_cnsa_2_profile }
    error.message.should eq "the CNSA 2.0 profile cannot be applied to this context: its client certificate verifier (#{CustomClientVerifier}) does not validate a chain to a trust anchor"
  end
end

# Read an application byte so both peers have finished logging before inspection.
private def negotiate_group(group : TLS::NamedGroup, hostname : String?) : TLS::NamedGroup
  server = TLS::Context::Server.new
  server.certificate_chain = datapath("beryl_client_certificates", "server.pem")
  server.private_key = datapath("beryl_client_certificates", "server.key")
  server.list_of_groups = [group]
  client = TLS::Context::Client.insecure
  client.list_of_groups = [group]
  client.list_of_key_share_groups = [group]

  TCPServer.open("127.0.0.1", 0_u8) do |listener|
    TCPSocket.open("127.0.0.1", listener.local_address.port) do |peer|
      listener.accept do |tcp|
        [peer, tcp].each do |socket|
          socket.read_timeout = 5_u8.seconds
          socket.write_timeout = 5_u8.seconds
        end
        result = Channel(TLS::NamedGroup | Exception).new(1_u8)
        spawn(name: "beryl-warning-server") do
          server_group = TLS::Socket::Server.open(tcp, server) do |socket|
            socket.write_byte(42_u8)
            socket.flush
            socket.group || fail "The TLS server completed the handshake without a negotiated group"
          end
          result.send(server_group)
        rescue error
          result.send(error)
          tcp.close
        end
        TLS::Socket::Client.open(peer, client, hostname: hostname) do |socket|
          socket.read_byte.should eq 42_u8
          negotiated = result.receive
          raise negotiated if negotiated.is_a?(Exception)
          client_group = socket.group || fail "The TLS client completed the handshake without a negotiated group"
          client_group.should eq negotiated
          negotiated
        end
      end
    end
  end
end

describe TLS::Socket do
  it "keeps hybrid and pure ML-KEM connections quiet" do
    Log.capture("crystal.beryl.tls", :warn) do |logs|
      negotiate_group(TLS::NamedGroup::X25519MLKEM768, "localhost").should eq TLS::NamedGroup::X25519MLKEM768
      negotiate_group(TLS::NamedGroup::MLKEM1024, "localhost").should eq TLS::NamedGroup::MLKEM1024
      logs.empty
    end
  end

  it "names both ends of a classical exchange with SNI and identifies unnamed peers without SNI" do
    {TLS::NamedGroup::X25519 => "localhost", TLS::NamedGroup::Secp256r1 => nil}.each do |group, hostname|
      Log.capture("crystal.beryl.tls", :warn) do |logs|
        negotiate_group(group, hostname).should eq group
        first = logs.next(:warn, /negotiated/).entry.message
        second = logs.next(:warn, /negotiated/).entry.message
        logs.empty
        warning = "negotiated #{group}, not the hybrid post-quantum key exchange X25519MLKEM768: traffic recorded now is open to a future quantum computer"
        [first, second].sort.should eq [
          "TLS client connection to #{hostname || "a server it did not name"} #{warning}",
          "TLS server connection for #{hostname || "a client that sent no server name"} #{warning}",
        ]
      end
    end
  end

  describe "#io" do
    it "returns the wrapped IO itself" do
      io = IO::Memory.new
      socket = TLS::Socket::Server.new(io, TLS::Context::Server.new, accept: false)
      begin
        socket.io.should be(io)
      ensure
        socket.close
      end
    end

    context "at the boundary before the first TLS record" do
      it "exposes the original TCP transport for deadlines before accepting a handshake" do
        TCPServer.open("127.0.0.1", 0_u8) do |listener|
          TCPSocket.open("127.0.0.1", listener.local_address.port) do
            listener.accept do |tcp|
              tcp.read_timeout = 2_u8.seconds
              socket = TLS::Socket::Server.new(tcp, TLS::Context::Server.new, accept: false)
              begin
                transport = socket.io
                transport.should be(tcp)
                fail "expected a TCP transport" unless transport.is_a?(TCPSocket)
                transport.read_timeout = 30_u8.seconds
                tcp.read_timeout.should eq 30_u8.seconds
                socket.read_timeout.should eq 30_u8.seconds
                socket.@outcome.should be_nil
              ensure
                socket.close
              end
            end
          end
        end
      end
    end

    context "just past the boundary of the socket lifetime" do
      it "continues to return the same transport after closing it with sync_close" do
        io = IO::Memory.new
        socket = TLS::Socket::Server.new(io, TLS::Context::Server.new, sync_close: true, accept: false)
        socket.io.should be(io)
        socket.io.closed?.should be_false
        socket.close
        socket.io.should be(io)
        socket.io.closed?.should be_true
        error = expect_raises(IO::Error) { socket.io.read_byte }
        error.message.should eq "Closed stream"
      end
    end
  end

  it "logs up to 253 bytes of the server name and cuts longer names at a UTF-8 boundary" do
    limit = "a" * 253_u8
    TLS::Socket.server_name_for_log("").should eq ""
    TLS::Socket.server_name_for_log(limit).should eq limit
    TLS::Socket.server_name_for_log(limit + "b").should eq limit + "..."
    prefix = "a" * 252_u8
    TLS::Socket.server_name_for_log(prefix + "é").should eq prefix + "..."
  end
end

describe TLS::Secp256r1Exchange do
  describe "#shared_secret" do
    # SEC 2 section 2.4.2, scalar one and the uncompressed generator G.
    scalar = Bytes.new(32_u8)
    scalar[31_u8] = 1_u8
    generator_x = "6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"
    generator_y = "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"
    share = "04#{generator_x}#{generator_y}".hexbytes

    it "sends G and agrees on the x coordinate of the peer's 65-byte point 2G" do
      exchange = TLS::Secp256r1Exchange.new(P256::PrivateKey.new(scalar))
      exchange.public_key_bytes.should eq share
      peer_x = "7cf27b188d034f7e8a52380304b51ac3c08969e277f21b35a60b48fc47669978"
      peer_y = "07775510db8ed040293d9ac69f7430dbba7dade63ce982299e04b79d227873d1"
      exchange.shared_secret("04#{peer_x}#{peer_y}".hexbytes).should eq peer_x.hexbytes
    end

    context "at the boundary of the required 65-byte encoding" do
      it "accepts the uncompressed generator" do
        exchange = TLS::Secp256r1Exchange.new(P256::PrivateKey.new(scalar))
        exchange.shared_secret(share).should eq generator_x.hexbytes
      end
    end

    context "just past the boundary of a valid uncompressed point" do
      wrong_prefix = share.dup
      wrong_prefix[0_u8] = 2_u8
      {
        "a missing share"                  => Bytes.empty,
        "a 64-byte share"                  => share[0_u8, 64_u8],
        "a 66-byte share"                  => share + Bytes[0],
        "a compressed tag on a full share" => wrong_prefix,
        "the SEC 1 point at infinity"      => Bytes[0],
      }.each do |description, invalid|
        it "refuses #{description}" do
          exchange = TLS::Secp256r1Exchange.new(P256::PrivateKey.new(scalar))
          error = expect_raises(TLS::Error) { exchange.shared_secret(invalid) }
          error.alert_description.should eq TLS::AlertDescription::IllegalParameter
          error.message.should eq "a secp256r1 share that is not an uncompressed point of 65 bytes"
        end
      end

      it "refuses the correctly framed off-curve point (0, 0)" do
        exchange = TLS::Secp256r1Exchange.new(P256::PrivateKey.new(scalar))
        point = Bytes.new(65_u8)
        point[0_u8] = 4_u8
        error = expect_raises(TLS::Error) { exchange.shared_secret(point) }
        error.alert_description.should eq TLS::AlertDescription::IllegalParameter
        error.message.should eq "a secp256r1 share off the curve: the bytes do not encode a P-256 public key"
      end
    end
  end
end

describe TLS::Secp384r1Exchange do
  it "uses the handshake randomness provider for the P-384 share" do
    randomness = FixedP384Randomness.new
    exchange = TLS::KeyExchange.generate(TLS::NamedGroup::Secp384r1, randomness)
    exchange.group.should eq TLS::NamedGroup::Secp384r1
    exchange.public_key_bytes.should eq randomness.key.public_key.to_uncompressed
    exchange.wipe
    randomness.key.to_slice.should eq Bytes.new(48_u8)
  end

  it "sends the uncompressed generator for scalar one and wipes the key" do
    scalar = Bytes.new(48_u8)
    scalar[47_u8] = 1_u8
    key = P384::PrivateKey.new(scalar)
    exchange = TLS::Secp384r1Exchange.new(key)
    # SEC 2 section 2.5.1, uncompressed G.
    generator_x = "aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7"
    generator_y = "3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f"
    share = "04#{generator_x}#{generator_y}".hexbytes
    exchange.public_key_bytes.should eq share
    exchange.shared_secret(share).should eq generator_x.hexbytes
    exchange.wipe
    key.to_slice.should eq Bytes.new(48_u8)
  end

  it "refuses missing, truncated, oversized and incorrectly tagged shares" do
    exchange = TLS::Secp384r1Exchange.new(P384::PrivateKey.new(Bytes.new(48_u8, 1_u8)))
    share = exchange.public_key_bytes
    wrong_tag = share.dup
    wrong_tag[0_u8] = 2_u8
    [Bytes.empty, share[0_u8, 96_u8], share + Bytes[0], wrong_tag].each do |invalid|
      error = expect_raises(TLS::Error) { exchange.shared_secret(invalid) }
      error.message.should eq "a secp384r1 share that is not an uncompressed point of 97 bytes"
      error.alert_description.should eq TLS::AlertDescription::IllegalParameter
    end
  end

  it "refuses a correctly framed point off the curve" do
    exchange = TLS::Secp384r1Exchange.new(P384::PrivateKey.new(Bytes.new(48_u8, 1_u8)))
    point = Bytes.new(97_u8)
    point[0_u8] = 4_u8
    error = expect_raises(TLS::Error) { exchange.shared_secret(point) }
    error.message.should eq "a secp384r1 share off the curve: the bytes do not encode a P-384 public key"
    error.alert_description.should eq TLS::AlertDescription::IllegalParameter
  end
end

private class FixedP384Randomness < TLS::HandshakeRandomness
  getter key = P384::PrivateKey.new(Bytes.new(48_u8, 1_u8))

  def generate_p384_key : P384::PrivateKey
    key
  end
end
