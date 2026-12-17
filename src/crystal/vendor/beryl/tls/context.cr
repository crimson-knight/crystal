require "./certified_key"
require "./certificate_verifier"
require "./session_ticket"
require "./limits"
require "./client_verify_mode"
require "./cnsa_2_profile"

module Crystal::Beryl::TLS
  # Whether a client checks the server's certificate chain.
  enum VerifyMode
    # Accept any chain (the CertificateVerify signature is still checked).
    None
    # Verify the chain to the trust store and the name (the default).
    Peer
  end

  # The settings a connection is made with, shaped like
  # `OpenSSL::SSL::Context` so the standard library and Amber can swap it in.
  abstract class Context
    # The cipher suites offered or accepted, in order of preference.
    property list_of_cipher_suites : Array(CipherSuite) = [
      CipherSuite::TLS_AES_128_GCM_SHA256, CipherSuite::TLS_CHACHA20_POLY1305_SHA256, CipherSuite::TLS_AES_256_GCM_SHA384,
    ]
    # The key exchange groups, in order of preference. The hybrid
    # X25519MLKEM768 comes first, so a connection whose peer supports it
    # is safe from a later quantum attack on its recorded traffic.
    # Secp384r1 comes last, for a peer that takes nothing else; a client
    # sends no share for it unless a server asks with HelloRetryRequest.
    # Each connection that does not negotiate a post-quantum group logs a
    # warning (see `Socket`).
    property list_of_groups : Array(NamedGroup) = [NamedGroup::X25519MLKEM768, NamedGroup::X25519, NamedGroup::Secp256r1, NamedGroup::Secp384r1]
    # The ALPN protocol names (RFC 7301), in order of preference.
    getter list_of_alpn_protocols : Array(String) = [] of String
    property limits : Limits = Limits.new
    # :nodoc:
    #
    # Where random values come from; replaced only by specs.
    property randomness : HandshakeRandomness = HandshakeRandomness.new

    # Whether this context holds every connection to the CNSA 2.0 profile
    # for TLS (see `require_cnsa_2_profile`).
    getter? requires_cnsa_2_profile : Bool = false

    # Holds every connection made with this context to negotiation rules
    # aligned with the Commercial National Security Algorithm Suite 2.0
    # (CNSA 2.0) algorithm choices for TLS 1.3
    # (`draft-becker-cnsa2-tls-profile-07`), with no fallback: a peer that
    # cannot meet them gets no connection (§5, "the session MUST fail if
    # any aspect of CNSA compliance is not achieved").
    #
    # It sets the cipher suites to TLS_AES_256_GCM_SHA384, the groups and
    # key shares to MLKEM1024 and the signature schemes to mldsa87, each on
    # its own, and from then on:
    # - a handshake does not start while any of those lists holds anything
    #   else, while a client skips server verification or uses a verifier
    #   that does not declare trust-anchor validation, while a server asks
    #   for client certificates without requiring one or uses a client
    #   verifier that does not declare trust-anchor validation (servers
    #   default to `ClientVerifyMode::None`), or while a chain this context
    #   presents is not an ML-DSA-87 chain;
    # - every certificate presented on the wire must carry an ML-DSA-87
    #   signature algorithm and the leaf must hold an ML-DSA-87 key, else
    #   `unsupported_certificate`; verifying those signatures and building
    #   the path to a trust anchor stay with the configured
    #   `CertificateVerifier` and `TrustStore`;
    # - a session is resumed only when it was established under the profile.
    #
    # Tickets and cached sessions from before this call are dropped. The
    # rest of the profile is how Beryl always behaves: TLS 1.3 alone,
    # `psk_dhe_ke` alone, no early data.
    #
    # Certification and formal validation (such as FIPS 140, NIAP, or
    # national security system accreditation) are outside Beryl's scope:
    # this switch enforces negotiation and presented-certificate algorithm
    # rules only. Certificate status (§11) and the CNSA certificate profile
    # stay with whoever issues and distributes the certificates and their
    # revocation lists.
    def require_cnsa_2_profile : Nil
      @requires_cnsa_2_profile = true
      @list_of_cipher_suites = [Cnsa2Profile::CIPHER_SUITE]
      @list_of_groups = [Cnsa2Profile::GROUP]
      apply_cnsa_2_profile
      # What the context already holds is checked now; every setting is
      # checked again, with the ones set later, when a connection starts.
      # The switch stays on either way, so a context that cannot meet the
      # profile makes no connection.
      violation = cnsa_2_profile_violation(is_starting_connection: false)
      raise Error.new("the CNSA 2.0 profile cannot be applied to this context: #{violation}") if violation
    end

    # :nodoc:
    #
    # Raises `Error` when this context requires the CNSA 2.0 profile and
    # its settings do not meet it. Each handshake calls it first, so the
    # order in which the settings and the switch were set does not matter.
    def check_cnsa_2_profile : Nil
      return unless requires_cnsa_2_profile?
      violation = cnsa_2_profile_violation
      raise Error.new("this context requires the CNSA 2.0 profile, and #{violation}") if violation
    end

    # Returns the first setting of this context that breaks the CNSA 2.0
    # profile, in words, or nil when every setting meets it. Every setting
    # a connection under the profile depends on is read here
    # (`Cnsa2Profile::CLIENT_SETTING_DECISIONS` and
    # `SERVER_SETTING_DECISIONS` list them all). With
    # *is_starting_connection* false, a setting that is still unset (a
    # server's certificate, a verifier built on first use) is passed over.
    def cnsa_2_profile_violation(*, is_starting_connection : Bool = true) : String?
      unless list_of_cipher_suites == [Cnsa2Profile::CIPHER_SUITE]
        return "its cipher suites are not TLS_AES_256_GCM_SHA384 alone"
      end
      return "its groups are not MLKEM1024 alone" unless list_of_groups == [Cnsa2Profile::GROUP]
      role_cnsa_2_profile_violation(is_starting_connection)
    end

    # :nodoc:
    #
    # The names of this context's settings (its instance variables), for the
    # spec that holds `Cnsa2Profile`'s decision tables complete.
    def list_of_setting_names : Array(String)
      {{ @type.instance_vars.map(&.name.stringify) }}
    end

    # Raises `ArgumentError` unless *list_of_schemes* is a list a TLS 1.3
    # peer may be sent: at least one scheme (RFC 9846 §4.2.3), each one that
    # CertificateVerify can carry and Beryl verifies.
    protected def check_signature_schemes(list_of_schemes : Array(SignatureScheme)) : Nil
      raise ArgumentError.new("a list of signature schemes holds at least one scheme") if list_of_schemes.empty?
      list_of_schemes.each do |scheme|
        next if scheme.ml_dsa? || CertificateVerifier::LIST_OF_VERIFIED_SIGNATURE_SCHEMES.includes?(scheme)
        raise ArgumentError.new("#{scheme} is not a scheme TLS 1.3 signs CertificateVerify with, or not one Beryl verifies")
      end
    end

    private abstract def apply_cnsa_2_profile : Nil
    private abstract def role_cnsa_2_profile_violation(is_starting_connection : Bool) : String?

    # :nodoc:
    #
    # Raises `Error` with `unsupported_certificate` when this context
    # requires the CNSA 2.0 profile and the peer's *list_of_certificates*
    # does not meet it.
    def check_cnsa_2_profile_of_peer_chain(list_of_certificates : Array(Certificates::Certificate)) : Nil
      return unless requires_cnsa_2_profile?
      violation = Cnsa2Profile.chain_violation(list_of_certificates)
      raise Error.new("the CNSA 2.0 profile is required, and #{violation}", AlertDescription::UnsupportedCertificate) if violation
    end

    # Sets the ALPN protocol names (RFC 7301), in order of preference.
    # Raises `ArgumentError` when any name is empty or longer than 255 bytes
    # (RFC 7301 §3.1).
    def list_of_alpn_protocols=(list_of_protocols : Array(String)) : Array(String)
      list_of_protocols.each { |protocol| check_alpn_protocol(protocol) }
      @list_of_alpn_protocols = list_of_protocols
    end

    # Sets one ALPN protocol, as `OpenSSL::SSL::Context#alpn_protocol=`.
    # Raises `ArgumentError` when *protocol* is empty or longer than 255
    # bytes (RFC 7301 §3.1).
    def alpn_protocol=(protocol : String) : String
      check_alpn_protocol(protocol)
      @list_of_alpn_protocols = [protocol]
      protocol
    end

    # Alias of `list_of_alpn_protocols=`.
    def alpn_protocols=(list_of_protocols : Array(String)) : Array(String)
      self.list_of_alpn_protocols = list_of_protocols
    end

    private def check_alpn_protocol(protocol : String) : Nil
      if protocol.bytesize == 0 || protocol.bytesize > 255
        raise ArgumentError.new("an ALPN protocol name must be 1 to 255 bytes, not #{protocol.bytesize}")
      end
    end

    # Client settings.
    #
    # ```
    # context = Crystal::Beryl::TLS::Context::Client.new # Mozilla roots, verify the name
    # socket = Crystal::Beryl::TLS::Socket::Client.new(tcp_socket, context, hostname: "example.com")
    # ```
    class Client < Context
      property verify_mode : VerifyMode = VerifyMode::Peer
      # The tickets kept for resumption.
      property session_cache : SessionCache = SessionCache.new
      # Whether GREASE values (RFC 8701) are sent.
      property? is_sending_grease : Bool = true
      # Whether the client uses middlebox compatibility mode (RFC 9846
      # Appendix D.4): a session id and a change_cipher_spec record.
      property? is_middlebox_compatible : Bool = true
      # The signature schemes accepted in CertificateVerify, in order. The
      # ML-DSA schemes (`MlDsa44`, `MlDsa65`, `MlDsa87`) are supported and
      # left out of this default: a context that lists one accepts a
      # server whose certificate holds an ML-DSA key.
      getter list_of_signature_schemes : Array(SignatureScheme) = [
        SignatureScheme::EcdsaSecp256r1Sha256, SignatureScheme::RsaPssRsaeSha256, SignatureScheme::RsaPssRsaeSha384,
        SignatureScheme::RsaPssRsaeSha512, SignatureScheme::Ed25519, SignatureScheme::EcdsaSecp384r1Sha384,
      ]
      # The groups the first ClientHello carries a key share for. Both
      # X25519MLKEM768 and X25519, as Chrome sends them, so a server
      # without ML-KEM answers with X25519 and no HelloRetryRequest.
      property list_of_key_share_groups : Array(NamedGroup) = [NamedGroup::X25519MLKEM768, NamedGroup::X25519]

      # Sets the schemes accepted in CertificateVerify. Raises
      # `ArgumentError` for an empty list and for a scheme TLS 1.3 does not
      # sign CertificateVerify with.
      def list_of_signature_schemes=(list_of_schemes : Array(SignatureScheme)) : Array(SignatureScheme)
        check_signature_schemes(list_of_schemes)
        @list_of_signature_schemes = list_of_schemes
      end

      @trust_store : Certificates::TrustStore? = nil
      @certificate_verifier : CertificateVerifier? = nil
      @certified_key : CertifiedKey? = nil
      @list_of_chain_certificates : Array(Certificates::Certificate)? = nil
      @private_key : Certificates::SigningKey? = nil

      # Reads the PEM certificate chain (leaf first) the client presents
      # when a server asks for a certificate, as
      # `OpenSSL::SSL::Context#certificate_chain=`.
      def certificate_chain=(path : String) : String
        @list_of_chain_certificates = Certificates.read_pem_chain(File.read(path))
        @certified_key = nil
        path
      end

      # Reads the PEM private key of the client certificate at *path*
      # (PKCS #8, SEC 1 or PKCS #1), as `OpenSSL::SSL::Context#private_key=`.
      def private_key=(path : String) : String
        @private_key = Certificates.read_private_key(File.read(path))
        @certified_key = nil
        path
      end

      def certified_key=(certified_key : CertifiedKey) : CertifiedKey
        @certified_key = certified_key
      end

      # The chain and key the client presents when a server sends a
      # CertificateRequest, or nil when none is configured (the client
      # then answers with an empty Certificate). Raises `Error` when only
      # the chain or only the key was set.
      def certified_key? : CertifiedKey?
        @certified_key ||= begin
          chain = @list_of_chain_certificates
          key = @private_key
          if chain && key
            CertifiedKey.new(chain, key)
          elsif chain
            raise Error.new("the client context has a certificate chain but no private key")
          elsif key
            raise Error.new("the client context has a private key but no certificate chain")
          end
        end
      end

      # A client that skips certificate verification, as
      # `OpenSSL::SSL::Context::Client.insecure`.
      def self.insecure : Client
        context = new
        context.verify_mode = VerifyMode::None
        context
      end

      # The roots chains are verified to; the pinned Mozilla set unless
      # set.
      def trust_store : Certificates::TrustStore
        @trust_store ||= Certificates::TrustStore.mozilla
      end

      def trust_store=(trust_store : Certificates::TrustStore) : Certificates::TrustStore
        @certificate_verifier = nil
        @trust_store = trust_store
      end

      # Trusts the certificates in the PEM file at *path* instead of the
      # Mozilla roots, as `OpenSSL::SSL::Context#ca_certificates=`.
      def ca_certificates=(path : String) : String
        self.trust_store = Certificates::TrustStore.from_pem(File.read(path))
        path
      end

      # Uses the operating system's bundle of roots.
      def use_system_trust_store : Nil
        self.trust_store = Certificates::TrustStore.system
      end

      # The verifier the handshake uses: set explicitly, or chosen from
      # `verify_mode` and `trust_store`.
      def certificate_verifier : CertificateVerifier
        @certificate_verifier ||= verify_mode.none? ? InsecureVerifier.new : WebPkiVerifier.new(trust_store)
      end

      def certificate_verifier=(verifier : CertificateVerifier) : CertificateVerifier
        @certificate_verifier = verifier
      end

      def verify_mode=(mode : VerifyMode) : VerifyMode
        @certificate_verifier = nil
        @verify_mode = mode
      end

      private def apply_cnsa_2_profile : Nil
        @list_of_key_share_groups = [Cnsa2Profile::GROUP]
        # The profile puts its own values first in every list, where a
        # GREASE value would otherwise lead.
        @is_sending_grease = false
        @list_of_signature_schemes = [Cnsa2Profile::SIGNATURE_SCHEME]
        @session_cache = SessionCache.new
      end

      private def role_cnsa_2_profile_violation(is_starting_connection : Bool) : String?
        return "its key shares are not MLKEM1024 alone" unless list_of_key_share_groups == [Cnsa2Profile::GROUP]
        return "its signature schemes are not mldsa87 alone" unless list_of_signature_schemes == [Cnsa2Profile::SIGNATURE_SCHEME]
        return "it does not verify the server's certificate" unless verify_mode.peer?
        return "it sends GREASE values, which would lead its lists" if is_sending_grease?
        # §8, §8.4: the server is authenticated by a chain to a trusted
        # authority, so the verifier in use has to be one that does that.
        verifier = is_starting_connection ? certificate_verifier : @certificate_verifier
        if verifier && !verifier.validates_chain_to_trust_anchor?
          return "its certificate verifier (#{verifier.class}) does not validate a chain to a trust anchor"
        end
        if key = certified_key?
          if violation = Cnsa2Profile.chain_violation(key.list_of_certificates)
            return "in its own chain, #{violation}"
          end
        end
        nil
      end
    end

    # Server settings.
    #
    # ```
    # context = Crystal::Beryl::TLS::Context::Server.new
    # context.certificate_chain = "chain.pem"
    # context.private_key = "server.key"
    # context.alpn_protocols = ["h2", "http/1.1"]
    # ```
    #
    # One server can present a certificate per name the client asks for
    # (its server_name, RFC 6066 §3). Each name is listed in lowercase
    # without a trailing dot:
    #
    # ```
    # site = Crystal::Beryl::TLS::CertifiedKey.from_pem(site_chain_pem, site_private_key_pem)
    # docs = Crystal::Beryl::TLS::CertifiedKey.from_pem(docs_chain_pem, docs_private_key_pem)
    # context.list_of_certified_keys_by_server_name = {
    #   "example.com" => site, "www.example.com" => site, "docs.example.org" => docs,
    # }
    # ```
    class Server < Context
      # The ticket lifetime the server states (and enforces).
      property ticket_lifetime : Time::Span = 2.hours
      # The most tickets a server sends after one handshake.
      LARGEST_SESSION_TICKET_COUNT = 16

      # The signature schemes this server asks for in a CertificateRequest
      # and accepts in a client's CertificateVerify, in order. The ML-DSA
      # schemes are supported and left out of this default.
      getter list_of_signature_schemes : Array(SignatureScheme) = CertificateVerifier::LIST_OF_VERIFIED_SIGNATURE_SCHEMES.dup

      # Sets the schemes asked of clients. Raises `ArgumentError` for an
      # empty list and for a scheme TLS 1.3 does not sign CertificateVerify
      # with.
      def list_of_signature_schemes=(list_of_schemes : Array(SignatureScheme)) : Array(SignatureScheme)
        check_signature_schemes(list_of_schemes)
        @list_of_signature_schemes = list_of_schemes
      end

      # How many tickets the server sends after a full handshake.
      getter session_ticket_count : Int32 = 1
      # The certificate presented for each server name, keyed by the name in
      # lowercase without a trailing dot. Names match exactly: a wildcard
      # certificate is listed under each name it serves. Empty (the default)
      # presents `certified_key` to every client. Set it with
      # `list_of_certified_keys_by_server_name=`; the hash returned here is
      # the context's own and is not to be changed in place.
      getter list_of_certified_keys_by_server_name : Hash(String, CertifiedKey) = {} of String => CertifiedKey
      # Whether a client that names no server, or a server
      # `list_of_certified_keys_by_server_name` does not list, is refused
      # with unrecognized_name. When false, such a client gets
      # `certified_key`. Consulted only when that hash has entries.
      property? refuses_unrecognized_server_names : Bool = true
      # Chooses the ALPN protocols a handshake selects from, in order of
      # preference, in place of `list_of_alpn_protocols`. Called once per
      # handshake whose client offers ALPN, so the list can follow the
      # server's load (for example, `http/1.1` alone once it holds as many
      # HTTP/2 connections as it serves). An empty list negotiates no
      # protocol, as an empty `list_of_alpn_protocols` does. Nil (the
      # default) uses `list_of_alpn_protocols`. Handshakes run concurrently,
      # so the proc must be safe to call from several fibers. A chooser that
      # raises ends the handshake with internal_error.
      property alpn_protocol_chooser : Proc(Array(String))? = nil
      @certified_key : CertifiedKey? = nil
      @list_of_chain_certificates : Array(Certificates::Certificate)? = nil
      @private_key : Certificates::SigningKey? = nil
      @ticket_key : Bytes

      def initialize
        @ticket_key = Random::Secure.random_bytes(32)
      end

      # Reads the PEM certificate chain (leaf first) at *path*.
      def certificate_chain=(path : String) : String
        @list_of_chain_certificates = Certificates.read_pem_chain(File.read(path))
        @certified_key = nil
        path
      end

      # Reads the PEM private key at *path* (PKCS #8, SEC 1 or PKCS #1).
      def private_key=(path : String) : String
        @private_key = Certificates.read_private_key(File.read(path))
        @certified_key = nil
        path
      end

      def certified_key=(certified_key : CertifiedKey) : CertifiedKey
        @certified_key = certified_key
      end

      # The single chain and key: presented to every client while
      # `list_of_certified_keys_by_server_name` is empty, and to clients the
      # hash does not list when `refuses_unrecognized_server_names?` is
      # false.
      def certified_key : CertifiedKey
        @certified_key ||= begin
          chain = @list_of_chain_certificates || raise Error.new("the server context has no certificate chain")
          key = @private_key || raise Error.new("the server context has no private key")
          CertifiedKey.new(chain, key)
        end
      end

      # Lists a certificate per server name, keeping a copy of
      # *certified_key_by_server_name*. Raises `ArgumentError` for a name that
      # is empty, not in lowercase, ends with a dot or holds a wildcard, since
      # no client name could ever match it.
      def list_of_certified_keys_by_server_name=(certified_key_by_server_name : Hash(String, CertifiedKey)) : Hash(String, CertifiedKey)
        certified_key_by_server_name.each_key do |server_name|
          if server_name.empty? || server_name != server_name.downcase || server_name.ends_with?('.') || server_name.includes?('*')
            raise ArgumentError.new("the server name #{server_name.inspect} must be listed in lowercase, without a trailing dot or a wildcard")
          end
        end
        @list_of_certified_keys_by_server_name = certified_key_by_server_name.dup
      end

      # The chain and key presented to a client that asked for
      # *server_name*: the entry of `list_of_certified_keys_by_server_name`
      # for the name in lowercase without a trailing dot, or
      # `certified_key` when that hash is empty. When the hash does not
      # list the name (or there is no name), raises an `Error` with
      # unrecognized_name if `refuses_unrecognized_server_names?`, and
      # returns `certified_key` otherwise.
      def certified_key_for_server_name(server_name : String?) : CertifiedKey
        return certified_key if @list_of_certified_keys_by_server_name.empty?
        if server_name
          if listed_key = @list_of_certified_keys_by_server_name[server_name.downcase.rchop('.')]?
            return listed_key
          end
        end
        if refuses_unrecognized_server_names?
          message = server_name ? "no certificate for the server name the client asked for" : "the client named no server, and this server presents a certificate per name"
          raise Error.new(message, AlertDescription::UnrecognizedName)
        end
        certified_key
      end

      # The 32-byte key session tickets are sealed under. Random per
      # context; set the same key on several processes to let them resume
      # each other's sessions.
      def ticket_key=(key : Bytes) : Bytes
        raise ArgumentError.new("a ticket key is 32 bytes, not #{key.size}") unless key.size == 32
        @ticket_key = key.dup
      end

      # :nodoc:
      def ticket_key : Bytes
        @ticket_key
      end

      # Sets how many tickets the server sends, from 0 (none) to
      # `LARGEST_SESSION_TICKET_COUNT`.
      def session_ticket_count=(count : Int32) : Int32
        unless 0 <= count <= LARGEST_SESSION_TICKET_COUNT
          raise ArgumentError.new("a session ticket count of #{count}; 0 to #{LARGEST_SESSION_TICKET_COUNT} are allowed")
        end
        @session_ticket_count = count
      end

      # Whether the server sends session tickets.
      def session_tickets_enabled? : Bool
        @session_ticket_count > 0
      end

      private def apply_cnsa_2_profile : Nil
        @list_of_signature_schemes = [Cnsa2Profile::SIGNATURE_SCHEME]
        @ticket_key = Random::Secure.random_bytes(32)
      end

      private def role_cnsa_2_profile_violation(is_starting_connection : Bool) : String?
        return "its signature schemes are not mldsa87 alone" unless list_of_signature_schemes == [Cnsa2Profile::SIGNATURE_SCHEME]
        if client_verify_mode.optional?
          return "it asks for a client certificate without requiring one (§8.4: an empty Certificate ends the handshake)"
        end
        # §8.4: a client chain not signed by a known, trusted authority ends
        # the handshake, so the verifier in use has to check that.
        if client_verify_mode.requests_certificate?
          verifier = is_starting_connection ? client_certificate_verifier : @client_certificate_verifier
          if verifier && !verifier.validates_chain_to_trust_anchor?
            return "its client certificate verifier (#{verifier.class}) does not validate a chain to a trust anchor"
          end
        end
        list_of_own_keys = list_of_certified_keys_by_server_name.values
        has_single_key = !@certified_key.nil? || !@list_of_chain_certificates.nil?
        list_of_own_keys << certified_key if has_single_key || (is_starting_connection && list_of_own_keys.empty?)
        list_of_own_keys.each do |key|
          if violation = Cnsa2Profile.chain_violation(key.list_of_certificates)
            return "in a chain it presents, #{violation}"
          end
        end
        nil
      end

      # Whether the server asks for a client certificate, and whether one is
      # required. `ClientVerifyMode::None` (the default) sends no
      # CertificateRequest.
      #
      # ```
      # context.client_verify_mode = Crystal::Beryl::TLS::ClientVerifyMode::Required
      # context.client_ca_certificates = "clients-ca.pem"
      # ```
      property client_verify_mode : ClientVerifyMode = ClientVerifyMode::None
      # The most bytes of distinguished names a CertificateRequest lists in
      # certificate_authorities (RFC 9846 §4.2.4). A client trust store whose
      # subject names take more is not listed, and the client picks its
      # certificate without the hint.
      property largest_certificate_authorities_bytesize : Int32 = 16_384
      @client_trust_store : Certificates::TrustStore? = nil
      @client_certificate_verifier : CertificateVerifier? = nil

      # Sets the client certificate mode as `OpenSSL::SSL::Context::Server`
      # takes it: `VerifyMode::Peer` requires a client certificate
      # (`ClientVerifyMode::Required`) and `VerifyMode::None` asks for none.
      def verify_mode=(mode : VerifyMode) : VerifyMode
        @client_verify_mode = mode.peer? ? ClientVerifyMode::Required : ClientVerifyMode::None
        mode
      end

      # `VerifyMode::Peer` when the server asks for a client certificate,
      # else `VerifyMode::None`.
      def verify_mode : VerifyMode
        @client_verify_mode.requests_certificate? ? VerifyMode::Peer : VerifyMode::None
      end

      # The roots client chains are verified to. Never defaults to a public
      # root set: a server that asks for client certificates names the
      # authorities it trusts to issue them.
      def client_trust_store : Certificates::TrustStore?
        @client_trust_store
      end

      def client_trust_store=(trust_store : Certificates::TrustStore) : Certificates::TrustStore
        @client_certificate_verifier = nil
        @client_trust_store = trust_store
      end

      # Trusts the certificates in the PEM file at *path* to issue client
      # certificates, as `OpenSSL::SSL::Context#ca_certificates=` does on a
      # server.
      def client_ca_certificates=(path : String) : String
        self.client_trust_store = Certificates::TrustStore.from_pem(File.read(path))
        path
      end

      # The verifier client chains go through: set explicitly, or a
      # `ClientCertificateVerifier` over `client_trust_store`. Raises an
      # `Error` when neither is set.
      def client_certificate_verifier : CertificateVerifier
        @client_certificate_verifier ||= begin
          trust_store = @client_trust_store ||
                        raise Error.new("the server context asks for client certificates but has no client trust store or verifier")
          ClientCertificateVerifier.new(trust_store)
        end
      end

      def client_certificate_verifier=(verifier : CertificateVerifier) : CertificateVerifier
        @client_certificate_verifier = verifier
      end
    end
  end
end
