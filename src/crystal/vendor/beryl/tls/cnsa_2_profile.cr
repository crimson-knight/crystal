require "./protocol"
require "../certificates"

module Crystal::Beryl::TLS
  # Negotiation rules aligned with the Commercial National Security Algorithm
  # Suite 2.0 (CNSA 2.0) algorithm choices for TLS 1.3
  # (`draft-becker-cnsa2-tls-profile-07`): the one cipher suite, key exchange
  # group and signature scheme it names, and the algorithm checks on every
  # certificate presented on the wire.
  #
  # `Context#require_cnsa_2_profile` applies these rules to a context.
  # Certification and formal validation (such as FIPS 140 or NSS accreditation)
  # are outside Beryl's scope: this switch enforces algorithm and negotiation
  # rules only. Cryptographic verification of certificate chains, path
  # building to a trust anchor, and the trust anchor's own key and signature
  # (when not sent on the wire) stay with the context's `CertificateVerifier`
  # and `TrustStore`.
  module Cnsa2Profile
    # §7.1: TLS_AES_256_GCM_SHA384, and no other suite.
    CIPHER_SUITE = CipherSuite::TLS_AES_256_GCM_SHA384
    # §7.2: ML-KEM-1024 on its own, for supported_groups and for key_share.
    GROUP = NamedGroup::MLKEM1024
    # §8.1, §8.2, §8.3 and §8.5: ML-DSA-87, for signature_algorithms,
    # signature_algorithms_cert, CertificateRequest and CertificateVerify.
    SIGNATURE_SCHEME = SignatureScheme::MlDsa87

    # Returns why *list_of_certificates* (a chain as sent on the wire, leaf
    # first) does not meet §8.4 and §8.5, or nil when it does: the leaf's key
    # is ML-DSA-87, since it signs CertificateVerify, and every certificate
    # presented in the chain carries an ML-DSA-87 signature algorithm.
    # Verifying those signatures cryptographically, building the path to a
    # trust anchor, and checking the trust anchor itself stay with the
    # context's `CertificateVerifier`.
    def self.chain_violation(list_of_certificates : Array(Certificates::Certificate)) : String?
      leaf = list_of_certificates.first? || return "no certificate was presented"
      unless leaf.subject_public_key_info.verification_key.is_a?(Crypto::V1::MLDSA87::VerificationKey)
        return "the leaf certificate's key is not an ML-DSA-87 key"
      end
      list_of_certificates.each_with_index do |certificate, index|
        unless certificate.signature_algorithm.scheme.ml_dsa87?
          return "certificate #{index} of the chain is not signed with ML-DSA-87"
        end
      end
      nil
    end

    # Returns why what a handshake negotiated does not meet the profile, or
    # nil when it does. *list_of_signature_schemes* holds the scheme of
    # every CertificateVerify of the handshake and *list_of_chains* every
    # chain presented in it, the server's first; both are empty for a
    # resumed session, which meets the profile when the session it resumes
    # did (*is_resuming_profile_session*) and the suite and the fresh key
    # exchange are the profile's.
    def self.negotiation_violation(cipher_suite : CipherSuite, group : NamedGroup?, list_of_signature_schemes : Array(SignatureScheme),
                                   list_of_chains : Array(Array(Certificates::Certificate)), *, is_resumed : Bool,
                                   is_resuming_profile_session : Bool) : String?
      return "the cipher suite is #{cipher_suite}, not #{CIPHER_SUITE}" unless cipher_suite == CIPHER_SUITE
      return "the key exchange group is #{group || "none"}, not #{GROUP}" unless group == GROUP
      if is_resumed
        return is_resuming_profile_session ? nil : "the resumed session was not established under the profile"
      end
      return "no CertificateVerify was sent" if list_of_signature_schemes.empty?
      list_of_signature_schemes.each do |scheme|
        return "a CertificateVerify was signed with #{scheme}, not #{SIGNATURE_SCHEME}" unless scheme == SIGNATURE_SCHEME
      end
      list_of_chains.each do |list_of_certificates|
        violation = chain_violation(list_of_certificates)
        return violation if violation
      end
      nil
    end

    # Every setting of a client context, with what the profile decides
    # about it: "checked" for one a handshake under the profile depends on
    # (`Context#cnsa_2_profile_violation` reads it at the start of every
    # connection), "set" for one the profile overwrites and then checks,
    # and "free" for one that cannot move a connection off the profile.
    # A spec compares the keys with the context's instance variables, so a
    # setting added later fails it until it is given a decision here.
    CLIENT_SETTING_DECISIONS = {
      "list_of_cipher_suites"      => "set: TLS_AES_256_GCM_SHA384 alone",
      "list_of_groups"             => "set: MLKEM1024 alone",
      "list_of_key_share_groups"   => "set: MLKEM1024 alone",
      "list_of_signature_schemes"  => "set: mldsa87 alone",
      "is_sending_grease"          => "set: off, so the profile's values lead every list",
      "requires_cnsa_2_profile"    => "set: the switch itself",
      "session_cache"              => "set: replaced; a cached session is offered only when it was established under the profile",
      "verify_mode"                => "checked: Peer",
      "certificate_verifier"       => "checked: validates chains to a trust anchor",
      "trust_store"                => "free: which anchors to trust is the deployment's choice; the chain rule holds every certificate presented to ML-DSA-87",
      "certified_key"              => "checked: an ML-DSA-87 chain when set; without one a CertificateRequest ends the handshake",
      "list_of_chain_certificates" => "checked: through certified_key",
      "private_key"                => "checked: through certified_key",
      "list_of_alpn_protocols"     => "free: application protocol names",
      "limits"                     => "free: sizes and counts",
      "randomness"                 => "free: replaced only by specs",
      "is_middlebox_compatible"    => "free: a dummy session id and change_cipher_spec, outside the profile's rules",
    }

    # The same for a server context.
    SERVER_SETTING_DECISIONS = {
      "list_of_cipher_suites"                    => "set: TLS_AES_256_GCM_SHA384 alone",
      "list_of_groups"                           => "set: MLKEM1024 alone",
      "list_of_signature_schemes"                => "set: mldsa87 alone",
      "requires_cnsa_2_profile"                  => "set: the switch itself",
      "ticket_key"                               => "set: replaced; whatever key is set later, a ticket is resumed only when it says, under that key's authentication, that its session met the profile",
      "certified_key"                            => "checked: an ML-DSA-87 chain",
      "list_of_chain_certificates"               => "checked: through certified_key",
      "private_key"                              => "checked: through certified_key",
      "list_of_certified_keys_by_server_name"    => "checked: ML-DSA-87 chains",
      "client_verify_mode"                       => "checked: None or Required",
      "client_certificate_verifier"              => "checked: validates chains to a trust anchor, when client certificates are asked for",
      "client_trust_store"                       => "free: which anchors to trust is the deployment's choice",
      "refuses_unrecognized_server_names"        => "free: every chain the context can present is checked",
      "session_ticket_count"                     => "free: how many tickets, each bound to the profile",
      "ticket_lifetime"                          => "free: bounded by RFC 9846",
      "largest_certificate_authorities_bytesize" => "free: a size",
      "alpn_protocol_chooser"                    => "free: application protocol names",
      "list_of_alpn_protocols"                   => "free: application protocol names",
      "limits"                                   => "free: sizes and counts",
      "randomness"                               => "free: replaced only by specs",
    }
  end
end
