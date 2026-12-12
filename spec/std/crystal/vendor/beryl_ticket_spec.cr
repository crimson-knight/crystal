require "../../spec_helper"
require "socket"
require "../../../../src/crystal/vendor/beryl"

private alias TLS = Crystal::Beryl::TLS

# The application byte follows NewSessionTicket. Reading it makes the client
# process and cache the ticket before we start the next handshake.
private def ticket_handshake_resumed?(server : TLS::Context::Server, client : TLS::Context::Client, now : Int64) : Bool
  TCPServer.open("127.0.0.1", 0_u8) do |listener|
    TCPSocket.open("127.0.0.1", listener.local_address.port) do |peer|
      listener.accept do |tcp|
        [peer, tcp].each do |socket|
          socket.read_timeout = 5_u8.seconds
          socket.write_timeout = 5_u8.seconds
        end
        result = Channel(Bool | Exception).new(1_u8)
        clock_reads = 0_u8
        clock = -> {
          clock_reads += 1_u8
          now
        }
        spawn(name: "beryl-ticket-server") do
          records = TLS::RecordLayer.new(tcp)
          outcome = TLS::ServerHandshake.new(records, server, now_unix_milliseconds: clock).perform
          records.write_application_data(Bytes[42])
          records.flush
          result.send(outcome.resumed?)
        rescue error
          result.send(error)
          tcp.close
        end

        TLS::Socket::Client.open(peer, client, hostname: "localhost") do |socket|
          socket.read_byte.should eq 42_u8
          resumed = result.receive
          raise resumed if resumed.is_a?(Exception)
          socket.resumed?.should eq resumed
          # Only issuance reads the clock on the first connection. Only an
          # offered ticket can trigger a read on the second connection.
          clock_reads.should eq 1_u8
          resumed
        end
      end
    end
  end
end

# The client keeps a fresh ticket while the server clock moves across expiry.
private def resumes_at_age?(age : Int32) : Bool
  server = TLS::Context::Server.new
  server.certificate_chain = datapath("beryl_client_certificates", "server.pem")
  server.private_key = datapath("beryl_client_certificates", "server.key")
  server.ticket_lifetime = 60_u8.seconds
  client = TLS::Context::Client.insecure
  issued_at = 1_800_000_000_123_i64
  cache = client.session_cache
  cache.size.should eq 0_u8
  ticket_handshake_resumed?(server, client, issued_at).should be_false
  cache.size.should eq 1_u8
  ticket = cache.take("localhost") || fail "expected a cached session ticket"
  cache.size.should eq 0_u8
  state = TLS::SealedSessionState.open(ticket.ticket, server.ticket_key) || fail "expected an authenticated ticket"
  state.issued_at_unix_milliseconds.should eq issued_at
  state.lifetime_seconds.should eq 60_u32
  cache.store(ticket)
  cache.size.should eq 1_u8

  server.session_ticket_count = 0
  resumed = ticket_handshake_resumed?(server, client, issued_at + age.to_i64)
  cache.size.should eq 0_u8
  resumed
end

describe TLS::ServerHandshake do
  describe "#perform" do
    it "issues a ticket on a full handshake and resumes halfway through its lifetime" do
      resumes_at_age?(30_000_i32).should be_true
    end

    context "at the boundary of the ticket lifetime" do
      it "resumes at the issue timestamp" do
        resumes_at_age?(0_i32).should be_true
      end

      it "resumes one millisecond before expiry" do
        resumes_at_age?(59_999_i32).should be_true
      end
    end

    context "just past the boundary of the ticket lifetime" do
      it "performs a full handshake one millisecond before issuance" do
        resumes_at_age?(-1_i32).should be_false
      end

      it "performs a full handshake exactly at expiry" do
        resumes_at_age?(60_000_i32).should be_false
      end

      it "performs a full handshake one millisecond after expiry" do
        resumes_at_age?(60_001_i32).should be_false
      end
    end
  end
end
