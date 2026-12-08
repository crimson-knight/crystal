module Crystal::Beryl::TLS
  # What a finished handshake hands to the connection: the suite, the
  # application traffic secrets, and what was negotiated.
  class HandshakeOutcome
    getter cipher_suite : CipherSuite
    getter client_application_traffic_secret : Bytes
    getter server_application_traffic_secret : Bytes
    getter exporter_master_secret : Bytes
    # The resumption master secret, for the tickets a server sends or a
    # client receives. A server socket wipes it once its handshake (and
    # the tickets sent with it) ends.
    getter resumption_master_secret : Bytes
    getter alpn_protocol : String?
    # The server name the client asked for (SNI).
    getter server_name : String?
    getter list_of_peer_certificates : Array(Certificates::Certificate)
    getter? resumed : Bool
    # The peer's record_size_limit, or nil when it sent none.
    getter peer_record_size_limit : Int32?
    # The negotiated group, or nil.
    getter group : NamedGroup?
    # Why what this handshake negotiated does not meet the CNSA 2.0 profile
    # for TLS (`Cnsa2Profile.negotiation_violation`), or nil when it does.
    getter cnsa_2_profile_violation : String?

    def initialize(@cipher_suite, @client_application_traffic_secret, @server_application_traffic_secret,
                   @exporter_master_secret, @resumption_master_secret, @alpn_protocol, @server_name,
                   @list_of_peer_certificates, @resumed, @peer_record_size_limit, @group,
                   @cnsa_2_profile_violation = "the handshake did not record what it negotiated")
    end

    # Whether the suite, the key exchange, every CertificateVerify and
    # every certificate presented in this handshake were the ones the CNSA
    # 2.0 profile names; for a resumed session, whether the session it
    # resumes was such a one and the fresh key exchange is ML-KEM-1024.
    # Read from what was negotiated, whatever the context required. It
    # says nothing about validation of the modules in use.
    def meets_cnsa_2_profile? : Bool
      @cnsa_2_profile_violation.nil?
    end
  end
end
